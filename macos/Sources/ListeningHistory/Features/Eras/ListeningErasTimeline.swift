import AppKit

/// One drawn era label. Inside placements live on the plate; external
/// placements sit above the band with a leader line when a plate is too narrow.
struct EraLabelPlacement: Equatable {
    let eraIndex: Int
    let text: String
    let subtitle: String?
    let rect: NSRect
    let isInside: Bool
}

final class EraTimelineAccessibilityElement: NSAccessibilityElement {
    weak var owner: EraTimelineView?
    let eraIndex: Int

    init(owner: EraTimelineView, eraIndex: Int) {
        self.owner = owner
        self.eraIndex = eraIndex
        super.init()
        setAccessibilityRole(.radioButton)
        setAccessibilityElement(true)
        setAccessibilityParent(owner)
    }

    override func accessibilityFrame() -> NSRect {
        // These AppKit overrides are nonisolated. Only read live geometry on the UI thread.
        guard Thread.isMainThread, let owner else { return .zero }
        return MainActor.assumeIsolated { [eraIndex] in
            guard let window = owner.window else { return .zero }
            let rects = owner.eraRects(in: owner.bounds)
            guard rects.indices.contains(eraIndex) else { return .zero }
            return window.convertToScreen(owner.convert(rects[eraIndex], to: nil))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard Thread.isMainThread, let owner else { return false }
        return MainActor.assumeIsolated { [eraIndex] in
            guard owner.eras.indices.contains(eraIndex) else { return false }
            owner.window?.makeFirstResponder(owner)
            owner.onSelect?(eraIndex)
            return true
        }
    }

    func update(era: ListeningErasReport.Era, isSelected: Bool) {
        var parts = [era.title, era.span, era.confidenceTitle]
        if let weeks = era.supportedWeeks {
            parts.append(ListeningErasPresentation.weekCount(weeks) + " supported")
        }
        setAccessibilityLabel(parts.joined(separator: ", "))
        setAccessibilityValue(NSNumber(value: isSelected))
        setAccessibilitySelected(isSelected)
        setAccessibilityEnabled(true)
    }
}

/// The hero chronology: a calibrated ruler, flat era plates whose widths are
/// real calendar days, empty stretches for unobserved time, thin amber marks
/// for sparse unmodeled blocks, and a single iris needle dropping from the
/// selected plate toward the story sheet below.
final class EraTimelineView: NSView {
    let eras: [ListeningErasReport.Era]
    let gaps: [ListeningErasReport.Gap]
    let suppressedBlocks: [ListeningErasReport.SuppressedBlock]

    var onSelect: ((Int) -> Void)?
    var selectedIndex: Int? {
        didSet {
            needsDisplay = true
            updateAccessibility()
        }
    }
    private var hoveredIndex: Int?
    private var tracking: NSTrackingArea?
    private var eraAccessibilityElements: [EraTimelineAccessibilityElement] = []

    static let preferredHeight: CGFloat = 196

    // Vertical rhythm of the strip (flipped coordinates, relative to top).
    private enum Zone {
        static let rulerLabelY: CGFloat = 0
        static let rulerTickY: CGFloat = 19
        static let externalRowY: [CGFloat] = [27, 43]
        static let labelHeight: CGFloat = 15
        static let bandTop: CGFloat = 64
        static let bandHeight: CGFloat = 72
        static var bandBottom: CGFloat { bandTop + bandHeight }
        static let suppressedY: CGFloat = bandBottom + 5
        static let suppressedHeight: CGFloat = 3
        static let annotationY: CGFloat = bandBottom + 13
        static let sparseAnnotationY: CGFloat = bandBottom + 31
    }

    init(report: ListeningErasReport) {
        eras = report.eras
        gaps = report.gaps
        suppressedBlocks = report.suppressedBlocks
        super.init(frame: .zero)
        wantsLayer = true
        focusRingType = .default
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Listening eras timeline")
        eraAccessibilityElements = eras.indices.map { EraTimelineAccessibilityElement(owner: self, eraIndex: $0) }
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }

    // MARK: Geometry

    private var dayBounds: (first: Int, count: Int)? {
        // Sparse outliers outside the modeled eras belong in coverage only.
        let first = eras.first?.start.dayNumber
        let last = eras.last?.end.dayNumber
        guard let first, let last, last >= first else { return nil }
        return (first, last - first + 1)
    }

    func bandRect(in bounds: NSRect) -> NSRect {
        NSRect(x: bounds.minX, y: bounds.minY + Zone.bandTop, width: max(1, bounds.width), height: Zone.bandHeight)
    }

    private func x(forDay day: Int, first: Int, count: Int, track: NSRect) -> CGFloat {
        // Reserve a compact, equal break for each unobserved interval. Use the
        // same projection for the ruler, sparse marks, mouse and AX hit targets.
        let gapWidth = min(42, track.width * 0.25 / CGFloat(max(1, gaps.count)))
        let modeledDays = count - gaps.reduce(0) { $0 + $1.dayCount }
        let dayWidth = (track.width - CGFloat(gaps.count) * gapWidth) / CGFloat(max(1, modeledDays))
        let clamped = min(first + count, max(first, day))
        var offset = CGFloat(clamped - first) * dayWidth
        for gap in gaps {
            let elapsed = min(gap.dayCount, max(0, clamped - gap.start.dayNumber))
            offset += CGFloat(elapsed) * (gapWidth / CGFloat(gap.dayCount) - dayWidth)
        }
        return track.minX + offset
    }

    private func spanRect(from start: Int, to endExclusive: Int, in bounds: NSRect) -> NSRect {
        guard let dayBounds else { return .zero }
        let track = bandRect(in: bounds)
        let x1 = x(forDay: start, first: dayBounds.first, count: dayBounds.count, track: track)
        let x2 = x(forDay: endExclusive, first: dayBounds.first, count: dayBounds.count, track: track)
        return NSRect(x: x1, y: track.minY, width: max(1, x2 - x1), height: track.height)
    }

    /// Flat plate rects. Widths stay proportional to calendar days; a 1pt
    /// seam keeps touching eras distinct.
    func eraRects(in bounds: NSRect) -> [NSRect] {
        guard dayBounds != nil else { return [] }
        return eras.map { era in
            let span = spanRect(from: era.start.dayNumber, to: era.end.dayNumber + 1, in: bounds)
            let seam: CGFloat = span.width > 4 ? 1 : 0
            return NSRect(x: span.minX + seam / 2, y: span.minY, width: max(1.5, span.width - seam), height: span.height)
        }
    }

    func gapRects(in bounds: NSRect) -> [NSRect] {
        guard dayBounds != nil else { return [] }
        return gaps.map { gap in
            spanRect(from: gap.start.dayNumber, to: gap.end.dayNumber + 1, in: bounds)
        }
    }

    func suppressedRects(in bounds: NSRect) -> [NSRect] {
        guard let dayBounds else { return [] }
        let base = bandRect(in: bounds)
        return suppressedBlocks.map { block in
            guard block.end.dayNumber >= dayBounds.first,
                  block.start.dayNumber < dayBounds.first + dayBounds.count else { return .zero }
            let span = spanRect(from: block.start.dayNumber, to: block.end.dayNumber + 1, in: bounds)
            return NSRect(x: span.minX + 1, y: base.minY + Zone.bandHeight + 5,
                          width: max(2, span.width - 2), height: Zone.suppressedHeight)
        }
    }

    /// Raw proportional widths in calendar days, used by geometry tests.
    func eraSpanWidths(in bounds: NSRect) -> [(days: Int, width: CGFloat)] {
        let rects = eraRects(in: bounds)
        return zip(eras, rects).map { ($0.dayCount, $1.width) }
    }

    // MARK: Label layout (collision-checked, never clipped)

    func timelineSubtitle(for era: ListeningErasReport.Era) -> String? {
        if let weeks = era.supportedWeeks { return "\(weeks) wk" }
        if let duration = era.durationMs { return FormatSupport.formatDuration(milliseconds: duration) }
        return nil
    }

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    func labelPlacements(in bounds: NSRect) -> [EraLabelPlacement] {
        let rects = eraRects(in: bounds)
        guard rects.count == eras.count, !eras.isEmpty else { return [] }
        let band = bandRect(in: bounds)
        let titleFont = EraType.text(12.5, .semibold)
        let subFont = EraType.figures(11, .medium)
        var inside: [Int: EraLabelPlacement] = [:]
        var external: [(index: Int, title: String, width: CGFloat, midX: CGFloat)] = []

        for (index, era) in eras.enumerated() {
            let rect = rects[index]
            let title = era.title
            let subtitle = timelineSubtitle(for: era)
            let titleWidth = textWidth(title, font: titleFont)
            let subWidth = subtitle.map { textWidth($0, font: subFont) } ?? 0
            let required = max(titleWidth, subWidth) + 16
            let canShowSub = subtitle != nil && rect.height >= 44 && rect.width >= subWidth + 16 && rect.width >= 70
            if rect.width >= max(required, 30) {
                let labelRect = NSRect(x: rect.minX + 4, y: band.minY + 4, width: rect.width - 8,
                                       height: rect.height - 8)
                inside[index] = EraLabelPlacement(
                    eraIndex: index,
                    text: title,
                    subtitle: canShowSub ? subtitle : nil,
                    rect: labelRect,
                    isInside: true
                )
            } else {
                let labelWidth = min(titleWidth + 10, bounds.width)
                guard titleWidth + 10 <= bounds.width else { continue }
                external.append((index, title, labelWidth, rect.midX))
            }
        }

        var placedRects: [NSRect] = []
        var externalPlacements: [EraLabelPlacement] = []
        // Selected narrow era gets first pick so its label is always present.
        let ordered = external.sorted { lhs, rhs in
            if selectedIndex == lhs.index { return true }
            if selectedIndex == rhs.index { return false }
            return lhs.index < rhs.index
        }
        for item in ordered {
            var placed: NSRect?
            for rowY in Zone.externalRowY {
                let x = min(max(item.midX - item.width / 2, bounds.minX), bounds.maxX - item.width)
                let rect = NSRect(x: x, y: bounds.minY + rowY, width: item.width, height: Zone.labelHeight)
                let padded = rect.insetBy(dx: -4, dy: 0)
                if !placedRects.contains(where: { $0.intersects(padded) }) {
                    placed = rect
                    break
                }
            }
            if let placed {
                placedRects.append(placed)
                externalPlacements.append(EraLabelPlacement(
                    eraIndex: item.index, text: item.title, subtitle: nil, rect: placed, isInside: false
                ))
            }
        }
        return (inside.values + externalPlacements).sorted { $0.eraIndex < $1.eraIndex }
    }

    // MARK: Hit testing & hover

    private func bandAndLabelHitIndex(at point: NSPoint) -> Int? {
        let bounds = self.bounds
        let rects = eraRects(in: bounds)
        for (index, rect) in rects.enumerated() where rect.contains(point) {
            return index
        }
        for placement in labelPlacements(in: bounds) where !placement.isInside && placement.rect.contains(point) {
            return placement.eraIndex
        }
        return nil
    }

    func eraIndex(at point: NSPoint) -> Int? {
        bandAndLabelHitIndex(at: point)
    }

    func selectFromPointer(_ point: NSPoint) {
        if let index = bandAndLabelHitIndex(at: point) {
            onSelect?(index)
        }
    }

    func handleKey(code: UInt16) -> Bool {
        guard !eras.isEmpty else { return false }
        switch code {
        case 123, 124: // left, right
            let delta = code == 123 ? -1 : 1
            let base = selectedIndex ?? (delta > 0 ? -1 : eras.count)
            let next = min(max(base + delta, 0), eras.count - 1)
            guard next != selectedIndex else { return false }
            onSelect?(next)
            return true
        case 115: // home
            guard selectedIndex != 0 else { return false }
            onSelect?(0)
            return true
        case 119: // end
            guard selectedIndex != eras.count - 1 else { return false }
            onSelect?(eras.count - 1)
            return true
        case 36, 49: // return, space
            guard selectedIndex == nil else { return false }
            onSelect?(0)
            return true
        default:
            return false
        }
    }

    // MARK: Events

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let bounds = self.bounds
        for rect in eraRects(in: bounds) {
            addCursorRect(rect, cursor: .pointingHand)
        }
        for placement in labelPlacements(in: bounds) where !placement.isInside {
            addCursorRect(placement.rect, cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectFromPointer(convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = eraIndex(at: point)
        if hit != hoveredIndex {
            hoveredIndex = hit
            needsDisplay = true
        }
        let bounds = self.bounds
        if let hit, eras.indices.contains(hit) {
            let era = eras[hit]
            var tip = "\(era.title), \(era.span). \(era.confidenceTitle)."
            if let weeks = era.supportedWeeks { tip += " \(ListeningErasPresentation.weekCount(weeks)) supported." }
            toolTip = tip
        } else if let gapIndex = gapRects(in: bounds).firstIndex(where: { $0.contains(point) }),
                  gaps.indices.contains(gapIndex) {
            let gap = gaps[gapIndex]
            toolTip = "Unobserved time, \(gap.span). \(ListeningErasPresentation.dayCount(gap.dayCount)) with no data."
        } else if let blockIndex = suppressedBlocks.indices.first(where: { index in
            let rect = suppressedRects(in: bounds)[index]
            return point.x >= rect.minX - 2 && point.x <= rect.maxX + 2 && point.y >= bandRect(in: bounds).minY && point.y <= bandRect(in: bounds).maxY + 12
        }) {
            let block = suppressedBlocks[blockIndex]
            var tip = "Sparse block left unmodeled, \(block.span)."
            if let plays = block.plays { tip += " \(plays) \(plays == 1 ? "play" : "plays")." }
            toolTip = tip
        } else {
            toolTip = nil
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
        toolTip = nil
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(code: event.keyCode) {
            super.keyDown(with: event)
        }
    }

    override var focusRingMaskBounds: NSRect {
        bandRect(in: bounds).insetBy(dx: -2, dy: -2)
    }

    override func drawFocusRingMask() {
        let rect = bandRect(in: bounds).insetBy(dx: 0, dy: 0)
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
    }

    // MARK: Drawing

    private func drawText(_ text: String, in rect: NSRect, font: NSFont, color: NSColor,
                          alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byClipping
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin],
                                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bounds = self.bounds
        let band = bandRect(in: bounds)
        guard band.width > 1, dayBounds != nil else { return }
        drawRuler(bounds: bounds, band: band)
        drawGapBaseline(bounds: bounds, band: band)
        drawEraPlates(bounds: bounds, band: band)
        drawSuppressedMarks(bounds: bounds, band: band)
        drawNeedle(bounds: bounds, band: band)
        drawExternalLabels(bounds: bounds, band: band)
        drawAnnotations(bounds: bounds, band: band)

        if window?.firstResponder === self {
            let ring = bandRect(in: bounds).insetBy(dx: -3, dy: -3)
            EraPalette.iris.withAlphaComponent(0.55).setStroke()
            let path = NSBezierPath(roundedRect: ring, xRadius: 4, yRadius: 4)
            path.lineWidth = 2
            path.stroke()
        }
    }

    private func drawRuler(bounds: NSRect, band: NSRect) {
        guard let dayBounds, !eras.isEmpty else { return }
        let startDate = CivilDate.fromDayNumber(dayBounds.first)
        let endDate = CivilDate.fromDayNumber(dayBounds.first + dayBounds.count - 1)
        let labelFont = EraType.figures(11, .medium)

        // Candidate ticks: the start of the record, then month starts across the span.
        var candidates: [(text: String, x: CGFloat)] = []
        let startText = "\(CivilDate.monthNames[startDate.month - 1]) \(startDate.year)"
        candidates.append((startText, bounds.minX))
        let observed = dayBounds.count - gaps.reduce(0) { $0 + $1.dayCount }
        let monthPixels = bounds.width / CGFloat(max(1, observed)) * 30.4
        let stepChoices = [1, 2, 3, 6, 12]
        let step = stepChoices.first(where: { CGFloat($0) * monthPixels >= 72 }) ?? 12
        var year = startDate.year
        var month = startDate.month
        var monthTickIndex = 0
        var guardCount = 0
        while guardCount < 2400 {
            guardCount += 1
            let date = CivilDate(year: year, month: month, day: 1)
            if date.dayNumber > endDate.dayNumber { break }
            if date.dayNumber >= startDate.dayNumber, monthTickIndex % step == 0,
               !gaps.contains(where: { ($0.start.dayNumber...$0.end.dayNumber).contains(date.dayNumber) }) {
                let x = x(forDay: date.dayNumber, first: dayBounds.first, count: dayBounds.count, track: band)
                let text: String
                if date.month == 1 {
                    text = "\(CivilDate.monthNames[0]) \(date.year)"
                } else if date.year != startDate.year {
                    text = "\(CivilDate.monthNames[date.month - 1]) \(date.year)"
                } else {
                    text = CivilDate.monthNames[date.month - 1]
                }
                if x > bounds.minX + 12, x < bounds.maxX - 12 {
                    candidates.append((text, x))
                }
            }
            if date.dayNumber >= startDate.dayNumber { monthTickIndex += 1 }
            month += 1
            if month > 12 { month = 1; year += 1 }
            if year > endDate.year || (year == endDate.year && month > endDate.month) { break }
        }

        var occupied: [NSRect] = []
        for candidate in candidates {
            let width = textWidth(candidate.text, font: labelFont) + 2
            let startsWithYear = candidate.x <= bounds.minX + 0.5
            var labelX = startsWithYear ? candidate.x : candidate.x - width / 2
            labelX = min(max(labelX, bounds.minX), max(bounds.minX, bounds.maxX - width))
            let labelRect = NSRect(x: labelX, y: bounds.minY + Zone.rulerLabelY, width: width, height: Zone.labelHeight)
            guard labelRect.maxX <= bounds.maxX + 0.5,
                  !occupied.contains(where: { $0.insetBy(dx: -10, dy: 0).intersects(labelRect) }) else { continue }
            occupied.append(labelRect)
            drawText(candidate.text, in: labelRect, font: labelFont, color: EraPalette.ash)
            EraPalette.hairline.setFill()
            NSRect(x: min(max(candidate.x, bounds.minX + 0.5), bounds.maxX - 0.5) - 0.5,
                   y: bounds.minY + Zone.rulerTickY, width: 1, height: 6).fill()
        }
    }

    private func drawGapBaseline(bounds: NSRect, band: NSRect) {
        // A dashed baseline and light cross-hatch marks denote compressed unobserved breaks
        // without implying inactivity.
        EraPalette.hairline.setFill()
        NSRect(x: bounds.minX, y: band.maxY, width: bounds.width, height: 1).fill()
        for rect in gapRects(in: bounds) where rect.width >= 3 {
            let breakPath = NSBezierPath()
            breakPath.lineWidth = 1
            EraPalette.ashDim.withAlphaComponent(0.32).setStroke()
            let inset = rect.insetBy(dx: 1, dy: 6)
            breakPath.move(to: NSPoint(x: inset.minX, y: inset.midY))
            breakPath.line(to: NSPoint(x: inset.maxX, y: inset.midY))
            let pattern: [CGFloat] = [3, 3]
            breakPath.setLineDash(pattern, count: pattern.count, phase: 0)
            breakPath.stroke()

            let edge = NSBezierPath()
            edge.lineWidth = 1
            EraPalette.ashDim.withAlphaComponent(0.45).setStroke()
            edge.move(to: NSPoint(x: rect.minX + 0.5, y: band.minY + 4))
            edge.line(to: NSPoint(x: rect.minX + 0.5, y: band.maxY - 4))
            edge.move(to: NSPoint(x: rect.maxX - 0.5, y: band.minY + 4))
            edge.line(to: NSPoint(x: rect.maxX - 0.5, y: band.maxY - 4))
            edge.stroke()
        }
    }

    private func drawEraPlates(bounds: NSRect, band: NSRect) {
        let rects = eraRects(in: bounds)
        let placements = labelPlacements(in: bounds)
        for (index, rect) in rects.enumerated() where eras.indices.contains(index) {
            let era = eras[index]
            let selected = selectedIndex == index
            let hovered = hoveredIndex == index
            let fill: NSColor
            if selected {
                fill = hovered ? EraPalette.irisFillHover : EraPalette.irisFill
            } else {
                fill = hovered ? EraPalette.irisQuietHover : EraPalette.irisQuiet
            }
            fill.setFill()
            rect.fill()

            // Confidence stripe along the bottom edge of unselected plates.
            let stripeColor: NSColor
            if selected {
                stripeColor = EraPalette.paper.withAlphaComponent(0.55)
            } else {
                stripeColor = EraPalette.confidenceStripe(for: era.confidence)
            }
            if rect.width >= 8 {
                stripeColor.setFill()
                NSRect(x: rect.minX, y: rect.maxY - 2.5, width: rect.width, height: 2.5).fill()
            }

            // Quiet hairline on the top and sides keeps dark plates crisp.
            if !selected {
                EraPalette.hairline.setStroke()
                let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
                outline.lineWidth = 1
                outline.stroke()
            }

            // Inside label.
            if let placement = placements.first(where: { $0.eraIndex == index && $0.isInside }) {
                let titleFont = EraType.text(12.5, selected ? .semibold : .medium)
                let titleColor = selected ? NSColor.white : EraPalette.paper.withAlphaComponent(0.94)
                let textRect = placement.rect
                if let subtitle = placement.subtitle {
                    let titleRect = NSRect(x: textRect.minX, y: rect.midY - 17, width: textRect.width, height: 16)
                    let subRect = NSRect(x: textRect.minX, y: rect.midY + 1, width: textRect.width, height: 14)
                    drawText(placement.text, in: titleRect, font: titleFont, color: titleColor, alignment: .center)
                    drawText(subtitle, in: subRect, font: EraType.figures(11, selected ? .medium : .regular),
                             color: selected ? NSColor.white.withAlphaComponent(0.78) : EraPalette.ash, alignment: .center)
                } else {
                    let titleRect = NSRect(x: textRect.minX, y: rect.midY - 8, width: textRect.width, height: 16)
                    drawText(placement.text, in: titleRect, font: titleFont, color: titleColor, alignment: .center)
                }
            }
        }
    }

    private func drawSuppressedMarks(bounds: NSRect, band: NSRect) {
        let rects = suppressedRects(in: bounds)
        for rect in rects where !rect.isEmpty {
            EraPalette.amber.withAlphaComponent(0.85).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height).fill()
            // Small end caps read as a measured block, not a modeled era.
            EraPalette.amber.setFill()
            NSRect(x: rect.minX, y: rect.minY - 2, width: 1, height: rect.height + 4).fill()
            NSRect(x: rect.maxX - 1, y: rect.minY - 2, width: 1, height: rect.height + 4).fill()
        }
    }

    private func drawNeedle(bounds: NSRect, band: NSRect) {
        guard let selectedIndex else { return }
        let rects = eraRects(in: bounds)
        guard rects.indices.contains(selectedIndex) else { return }
        let centerX = rects[selectedIndex].midX
        EraPalette.iris.setFill()
        // Drop line from the plate to the bottom of the strip.
        NSRect(x: centerX - 0.75, y: band.maxY, width: 1.5, height: max(0, bounds.maxY - band.maxY)).fill()
        // Read-head arrow pointing down out of the selected plate.
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: centerX - 4.5, y: band.maxY - 1))
        arrow.line(to: NSPoint(x: centerX + 4.5, y: band.maxY - 1))
        arrow.line(to: NSPoint(x: centerX, y: band.maxY + 6))
        arrow.close()
        arrow.fill()
    }

    private func drawExternalLabels(bounds: NSRect, band: NSRect) {
        let placements = labelPlacements(in: bounds)
        let rects = eraRects(in: bounds)
        for placement in placements where !placement.isInside {
            let selected = selectedIndex == placement.eraIndex
            let color = selected ? EraPalette.paper : EraPalette.ash
            // Leader from label down to the plate's top edge.
            let leaderX = min(max(placement.rect.midX, placement.rect.minX + 3), placement.rect.maxX - 3)
            let targetX: CGFloat
            if rects.indices.contains(placement.eraIndex) {
                let r = rects[placement.eraIndex]
                targetX = min(max(leaderX, r.minX + 0.5), max(r.minX + 0.5, r.maxX - 0.5))
            } else {
                targetX = leaderX
            }
            let leader = NSBezierPath()
            leader.lineWidth = 1
            (selected ? EraPalette.iris : EraPalette.ashDim.withAlphaComponent(0.7)).setStroke()
            leader.move(to: NSPoint(x: leaderX, y: placement.rect.maxY))
            leader.line(to: NSPoint(x: targetX, y: band.minY))
            leader.stroke()
            drawText(placement.text, in: placement.rect, font: EraType.text(12, selected ? .semibold : .medium),
                     color: color, alignment: .center)
        }
    }

    private func drawAnnotations(bounds: NSRect, band: NSRect) {
        let font = EraType.text(11.5, .regular)
        struct Note { let text: String; let color: NSColor; let midX: CGFloat; let rowY: CGFloat }
        var gapNotes: [Note] = []
        for (index, rect) in gapRects(in: bounds).enumerated() where gaps.indices.contains(index) {
            let gap = gaps[index]
            let candidates = ["\(ListeningErasPresentation.dayCount(gap.dayCount)) gap", "\(gap.dayCount) days", "\(gap.dayCount)d"]
            let fitLimit = min(bounds.width, max(rect.width + 52, 48))
            for text in candidates {
                let width = textWidth(text, font: font) + 8
                if width <= fitLimit {
                    gapNotes.append(Note(text: text, color: EraPalette.ashDim, midX: rect.midX, rowY: Zone.annotationY))
                    break
                }
            }
        }
        func place(_ notes: [Note]) {
            var occupied: [NSRect] = []
            for note in notes.sorted(by: { $0.midX < $1.midX }) {
                let width = textWidth(note.text, font: font)
                let pad: CGFloat = 5
                var x = note.midX - width / 2
                x = min(max(x, bounds.minX + pad), bounds.maxX - width - pad)
                let knockRect = NSRect(x: x - pad, y: bounds.minY + note.rowY - 2, width: width + pad * 2, height: Zone.labelHeight + 4)
                guard !occupied.contains(where: { $0.intersects(knockRect.insetBy(dx: -4, dy: 0)) }) else { continue }
                guard knockRect.maxX <= bounds.maxX + 0.5, knockRect.minX >= bounds.minX - 0.5 else { continue }
                occupied.append(knockRect)
                EraPalette.night.setFill()
                knockRect.fill()
                drawText(note.text, in: NSRect(x: x, y: bounds.minY + note.rowY, width: width, height: Zone.labelHeight),
                         font: font, color: note.color, alignment: .center)
            }
        }
        // Keep sparse/unmodeled blocks quiet so the timeline focuses on real
        // listening eras instead of debug annotations.
        place(gapNotes)
    }

    // MARK: Accessibility

    private func updateAccessibility() {
        if let selectedIndex, eras.indices.contains(selectedIndex) {
            let era = eras[selectedIndex]
            setAccessibilityValue("\(era.title) selected, \(era.span)")
        } else if eras.isEmpty {
            setAccessibilityValue("No modeled eras")
        } else {
            setAccessibilityValue("No era selected")
        }
        for (index, element) in eraAccessibilityElements.enumerated() where eras.indices.contains(index) {
            element.update(era: eras[index], isSelected: selectedIndex == index)
        }
    }

    override func accessibilityChildren() -> [Any]? {
        eraAccessibilityElements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        guard let selectedIndex, eraAccessibilityElements.indices.contains(selectedIndex) else { return [] }
        return [eraAccessibilityElements[selectedIndex]]
    }
}
