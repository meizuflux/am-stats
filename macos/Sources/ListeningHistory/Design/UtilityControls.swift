import AppKit
import QuartzCore

// MARK: - Artist finder combo box

/// Borderless `NSComboBox` subclass that draws its own dark inset search chrome,
/// magnifier, clear affordance and chevron while preserving native completion,
/// dropdown, field-editor and delegate behaviour.
final class ArtistSearchComboBox: NSComboBox {
    var placeholderText: String = "Find artist…" {
        didSet {
            setAccessibilityPlaceholderValue(placeholderText)
            needsDisplay = true
        }
    }
    var onClear: (() -> Void)?

    private(set) var isHovered = false
    private(set) var isPressed = false
    private var trackingArea: NSTrackingArea?

    private let leadingInset: CGFloat = 27
    private let trailingInset: CGFloat = 44

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let customCell = ArtistSearchComboBoxCell()
        customCell.isBordered = false
        customCell.drawsBackground = false
        customCell.focusRingType = .none
        customCell.isEditable = true
        customCell.isSelectable = true
        customCell.isEnabled = true
        customCell.wraps = false
        customCell.isScrollable = true
        customCell.usesSingleLineMode = true
        customCell.lineBreakMode = .byTruncatingTail
        customCell.alignment = .left
        cell = customCell
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        controlSize = .small
        font = FontSupport.system(size: 11.5, weight: .regular)
        textColor = Theme.textPrimary
        placeholderString = ""
        setAccessibilityPlaceholderValue(placeholderText)
        completes = true
        numberOfVisibleItems = 12
        setAccessibilityRole(.comboBox)
        setAccessibilityHelp("Type to find an artist. Return selects a match, Escape clears the filter.")

        for name in [
            NSControl.textDidBeginEditingNotification,
            NSControl.textDidEndEditingNotification,
            NSControl.textDidChangeNotification
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(editingStateDidChange(_:)),
                name: name,
                object: self
            )
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    var isFocused: Bool {
        guard let window else { return false }
        return window.firstResponder === self || window.firstResponder === currentEditor()
    }

    var clearRect: NSRect? {
        guard !stringValue.isEmpty else { return nil }
        return NSRect(x: bounds.maxX - 42, y: bounds.midY - 8, width: 16, height: 16)
    }

    private var chevronRect: NSRect {
        NSRect(x: bounds.maxX - 26, y: bounds.midY - 8, width: 16, height: 16)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 170, height: 30)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .comboBox }

    @objc private func editingStateDidChange(_ notification: Notification) {
        syncAccessibilityValue()
        needsDisplay = true
    }

    private func syncAccessibilityValue() {
        setAccessibilityValue(stringValue)
    }

    func refreshAppearance() {
        syncAccessibilityValue()
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        needsDisplay = true
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        needsDisplay = true
        return result
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if !isPressed { needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let clearRect, clearRect.contains(point) {
            performClear()
            return
        }
        isPressed = true
        needsDisplay = true
        if chevronRect.contains(point),
           let synthetic = NSEvent.mouseEvent(
               with: .leftMouseDown,
               location: convert(NSPoint(x: bounds.maxX - 6, y: bounds.midY), to: nil),
               modifierFlags: event.modifierFlags,
               timestamp: event.timestamp,
               windowNumber: event.windowNumber,
               context: nil,
               eventNumber: event.eventNumber,
               clickCount: 1,
               pressure: event.pressure
           ) {
            super.mouseDown(with: synthetic)
        } else {
            super.mouseDown(with: event)
        }
        isPressed = false
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        needsDisplay = true
        super.mouseUp(with: event)
    }

    /// Clears the search text and notifies the owner so an active filter can reset.
    func performClear() {
        stringValue = ""
        if let editor = currentEditor() as? NSTextView {
            editor.string = ""
        }
        syncAccessibilityValue()
        needsDisplay = true
        onClear?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let focused = isFocused
        let radius: CGFloat = 8
        let face = NSRect(x: 0.75, y: 0.75, width: max(0, bounds.width - 1.5), height: max(0, bounds.height - 1.5))
        let shape = NSBezierPath(roundedRect: face, xRadius: radius, yRadius: radius)

        if focused {
            Theme.surface.setFill()
            shape.fill()
            Theme.focusRing.setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
            let inner = NSBezierPath(
                roundedRect: face.insetBy(dx: 1.6, dy: 1.6),
                xRadius: radius - 1.4,
                yRadius: radius - 1.4
            )
            Theme.raspberryBorder.withAlphaComponent(0.55).setStroke()
            inner.lineWidth = 0.75
            inner.stroke()
        } else if isPressed {
            Theme.controlSurfacePressed.withAlphaComponent(0.75).setFill()
            shape.fill()
            Theme.raspberryBorder.withAlphaComponent(0.9).setStroke()
            shape.lineWidth = 0.75
            shape.stroke()
        } else if isHovered {
            Theme.controlSurfaceHover.setFill()
            shape.fill()
            Theme.border.setStroke()
            shape.lineWidth = 0.75
            shape.stroke()
        } else {
            Theme.surface.setFill()
            shape.fill()
            Theme.borderSubtle.setStroke()
            shape.lineWidth = 0.75
            shape.stroke()
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let textRect = NSRect(
            x: leadingInset,
            y: bounds.midY - 8,
            width: max(0, bounds.width - leadingInset - trailingInset),
            height: 16
        )
        if stringValue.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 11.5, weight: .regular),
                .foregroundColor: Theme.textTertiary,
                .paragraphStyle: paragraph
            ]
            (placeholderText as NSString).draw(in: textRect, withAttributes: attrs)
        } else if currentEditor() == nil {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 11.5, weight: .regular),
                .foregroundColor: Theme.textPrimary,
                .paragraphStyle: paragraph
            ]
            (stringValue as NSString).draw(in: textRect, withAttributes: attrs)
        }

        drawMagnifier(focused: focused)
        drawChevron(focused: focused)
        drawClear(focused: focused)
    }

    /// Converts a visual "up by dy" offset into view coordinates.
    private func visualUp(_ dy: CGFloat) -> CGFloat { isFlipped ? -dy : dy }

    private func drawMagnifier(focused: Bool) {
        let color = focused ? Theme.raspberryDeep : (isHovered ? Theme.textSecondary : Theme.textTertiary)
        color.setStroke()
        let center = NSPoint(x: 15, y: bounds.midY + visualUp(0.8))
        let ring = NSBezierPath(
            ovalIn: NSRect(x: center.x - 3.1, y: center.y - 3.1, width: 6.2, height: 6.2)
        )
        ring.lineWidth = 1.25
        ring.stroke()
        let handle = NSBezierPath()
        handle.move(to: NSPoint(x: center.x + 2.5, y: center.y + visualUp(-2.5)))
        handle.line(to: NSPoint(x: center.x + 5.1, y: center.y + visualUp(-5.1)))
        handle.lineWidth = 1.35
        handle.lineCapStyle = .round
        handle.stroke()
    }

    private func drawChevron(focused: Bool) {
        let color = focused ? Theme.raspberryDeep : (isHovered ? Theme.textPrimary : Theme.textSecondary)
        color.setStroke()
        let center = NSPoint(x: chevronRect.midX, y: chevronRect.midY)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: center.x - 3.3, y: center.y + visualUp(1.7)))
        path.line(to: NSPoint(x: center.x, y: center.y + visualUp(-1.6)))
        path.line(to: NSPoint(x: center.x + 3.3, y: center.y + visualUp(1.7)))
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private func drawClear(focused: Bool) {
        guard let clearRect else { return }
        let color = focused ? Theme.textSecondary : Theme.textTertiary
        let circle = NSBezierPath(ovalIn: clearRect)
        (isHovered ? Theme.controlSurfaceHover : Theme.surfaceSubtle).setFill()
        circle.fill()
        Theme.borderSubtle.setStroke()
        circle.lineWidth = 0.5
        circle.stroke()
        color.setStroke()
        let cx = clearRect.midX
        let cy = clearRect.midY
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: cx - 2.5, y: cy - 2.5))
        cross.line(to: NSPoint(x: cx + 2.5, y: cy + 2.5))
        cross.move(to: NSPoint(x: cx + 2.5, y: cy - 2.5))
        cross.line(to: NSPoint(x: cx - 2.5, y: cy + 2.5))
        cross.lineWidth = 1.2
        cross.lineCapStyle = .round
        cross.stroke()
    }

    override func resetCursorRects() {
        if let clearRect {
            addCursorRect(clearRect, cursor: .pointingHand)
        }
    }
}

/// Custom combo cell that insets the editor/text area and suppresses the stock
/// native combo arrow (the owning control paints its own chevron).
final class ArtistSearchComboBoxCell: NSComboBoxCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        NSRect(
            x: rect.minX + 27,
            y: rect.minY + 1,
            width: max(0, rect.width - 27 - 44),
            height: max(0, rect.height - 2)
        )
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        drawingRect(forBounds: rect)
    }

    /// The owning `ArtistSearchComboBox` paints the field, text, icons and focus
    /// ring itself; suppress the stock combo cell chrome and arrow entirely.
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {}
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

// MARK: - Shared period menu picker

/// Custom-drawn period picker shared by Insights and Statistics. Keeps the
/// native menu popup behaviour while preserving hover, focus ring, tooltip,
/// accessibility label, and appearance refresh.
struct PeriodPickerItem {
    let key: String
    let title: String
    let selected: Bool
}

final class PeriodPickerButton: NSButton {
    var onSelect: ((String) -> Void)?
    var menuItems: [PeriodPickerItem] = []
    private var hovering = false
    private var trackingArea: NSTrackingArea?
    private let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        font = InsightType.system(13.5, .semibold)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setTitle(_ title: String) {
        self.title = title
        setAccessibilityLabel("Period, \(title)")
        toolTip = "Choose historical period (← older, → newer)"
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func refreshAppearance() {
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let f = font ?? InsightType.system(13.5, .semibold)
        let textW = ceil(NSAttributedString(string: title, attributes: [.font: f]).size().width)
        return NSSize(width: max(124, textW + 42), height: 30)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        showMenu()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        showMenu()
    }

    @objc private func showMenu() {
        guard onSelect != nil, !menuItems.isEmpty else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in menuItems {
            let menuItem = NSMenuItem(title: item.title, action: #selector(choose(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = item.key
            menuItem.state = item.selected ? .on : .off
            menu.addItem(menuItem)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        onSelect?(key)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        (hovering ? InsightsTone.accentSoft.withAlphaComponent(0.55) : InsightsTone.evidenceFill).setFill()
        path.fill()
        (hovering ? InsightsTone.accentBorder : InsightsTone.cardBorder).setStroke()
        path.lineWidth = 0.75
        path.stroke()

        let f = font ?? InsightType.system(13.5, .semibold)
        let attr = NSAttributedString(string: title, attributes: [.font: f, .foregroundColor: InsightsTone.ink])
        let size = attr.size()
        let textY = isFlipped ? rect.midY - size.height * 0.5 - 0.5 : rect.midY - size.height * 0.5
        attr.draw(in: NSRect(x: 12, y: textY, width: max(10, rect.width - 34), height: ceil(size.height) + 2))

        if let chevron, let configured = chevron.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold)) {
            let cw: CGFloat = 10
            let ch: CGFloat = 6.5
            let cr = NSRect(x: rect.maxX - 11 - cw, y: rect.midY - ch * 0.5, width: cw, height: ch)
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext.current?.cgContext,
               let cg = configured.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                if isFlipped {
                    ctx.translateBy(x: 0, y: cr.minY + cr.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                }
                ctx.clip(to: cr, mask: cg)
                ctx.setFillColor(InsightsTone.secondary.cgColor)
                ctx.fill(cr)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

// MARK: - Range segmented/pill control

/// Custom-drawn `NSSegmentedControl` replacement for the Overview range pills.
/// Keeps the `NSSegmentedControl` API (`selectedSegment`, target/action) while
/// rendering a dark inset track with an iris selected segment and custom focus ring.
final class UtilityRangeControl: NSSegmentedControl {
    let labels: [String]
    var segmentAccessibilityLabels: [String]
    var segmentDisplayLabels: [String?]?
    let segmentWidths: [CGFloat]?
    private(set) var overrideHeight: CGFloat?
    private(set) var hoveredSegment: Int?
    private(set) var pressedSegment: Int?
    private var hoverTrackingArea: NSTrackingArea?

    static let segmentWidth: CGFloat = 40
    static let controlHeight: CGFloat = 26

    init(labels: [String], accessibilityLabels: [String], segmentWidths: [CGFloat]?, height: CGFloat) {
        self.labels = labels
        self.segmentAccessibilityLabels = accessibilityLabels
        self.segmentWidths = segmentWidths
        self.overrideHeight = height
        super.init(frame: .zero)
        segmentStyle = .rounded
        trackingMode = .selectOne
        focusRingType = .none
        setAccessibilityRole(.group)
        setAccessibilityHelp("Select the Overview time range (⌘1–⌘4)")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    private var resolvedWidths: [CGFloat] {
        if let segmentWidths, segmentWidths.count == labels.count {
            return segmentWidths
        }
        return [CGFloat](repeating: Self.segmentWidth, count: max(1, labels.count))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(
            width: resolvedWidths.reduce(0, +),
            height: overrideHeight ?? Self.controlHeight
        )
    }

    func effectiveLabel(at index: Int) -> String? {
        guard labels.indices.contains(index) else { return nil }
        if let custom = segmentDisplayLabels, custom.indices.contains(index), let value = custom[index] {
            return value
        }
        return labels[index]
    }

    func setDisplayLabel(_ label: String?, forSegment index: Int) {
        guard labels.indices.contains(index) else { return }
        var labelsForDisplay = segmentDisplayLabels ?? [String?](repeating: nil, count: labels.count)
        while labelsForDisplay.count < labels.count { labelsForDisplay.append(nil) }
        guard labelsForDisplay[index] != label else { return }
        labelsForDisplay[index] = label
        segmentDisplayLabels = labelsForDisplay
        needsDisplay = true
    }

    func setAccessibilityLabel(_ label: String, forSegment index: Int) {
        guard segmentAccessibilityLabels.indices.contains(index) else { return }
        if segmentAccessibilityLabels[index] != label {
            segmentAccessibilityLabels[index] = label
        }
    }

    override var selectedSegment: Int {
        didSet {
            if selectedSegment != oldValue { needsDisplay = true }
        }
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                hoveredSegment = nil
                pressedSegment = nil
            }
            needsDisplay = true
        }
    }

    var isFocused: Bool {
        window?.firstResponder === self
    }

    func segmentRect(at index: Int) -> NSRect {
        let widths = resolvedWidths
        let total = max(1, widths.reduce(0, +))
        let scale = bounds.width / total
        var originX: CGFloat = 0
        for i in 0..<min(max(0, index), widths.count) {
            originX += widths[i]
        }
        let width = widths.indices.contains(index) ? widths[index] * scale : 0
        return NSRect(x: originX * scale, y: 0, width: width, height: bounds.height)
    }

    func segmentIndex(at point: NSPoint) -> Int? {
        guard bounds.contains(point), !labels.isEmpty else { return nil }
        let widths = resolvedWidths
        let total = max(1, widths.reduce(0, +))
        let scale = bounds.width / total
        guard scale > 0 else { return nil }
        let targetX = point.x / scale
        var cursor: CGFloat = 0
        for index in 0..<min(labels.count, widths.count) {
            cursor += widths[index]
            if targetX < cursor || index == labels.count - 1 {
                return index
            }
        }
        return nil
    }

    /// Selects a segment, optionally firing the control's target/action.
    func selectSegment(_ index: Int, postAction: Bool) {
        guard labels.indices.contains(index) else { return }
        let changed = selectedSegment != index
        if changed { selectedSegment = index }
        if postAction && isEnabled {
            _ = sendAction(action, to: target)
        }
    }

    func refreshAppearance() {
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        needsDisplay = true
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        needsDisplay = true
        return result
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredSegment != nil {
            hoveredSegment = nil
            needsDisplay = true
        }
    }

    private func updateHover(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        let segment = segmentIndex(at: point)
        if hoveredSegment != segment {
            hoveredSegment = segment
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let initial = segmentIndex(at: point) else { return }
        pressedSegment = initial
        hoveredSegment = initial
        needsDisplay = true

        var tracking = initial
        var releasePoint = point
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let local = convert(next.locationInWindow, from: nil)
            releasePoint = local
            let current = segmentIndex(at: local)
            if current != tracking {
                tracking = current ?? -1
                hoveredSegment = current
                pressedSegment = current
                needsDisplay = true
            }
            if next.type == .leftMouseUp {
                break
            }
        }
        completeMouseTracking(initialSegment: initial, releasePoint: releasePoint)
    }

    private func completeMouseTracking(initialSegment: Int, releasePoint: NSPoint) {
        let released = hoveredSegment
        pressedSegment = nil
        hoveredSegment = segmentIndex(at: releasePoint)
        needsDisplay = true
        if let released, released == initialSegment {
            selectSegment(released, postAction: true)
        }
    }

    override func mouseUp(with event: NSEvent) {
        pressedSegment = nil
        needsDisplay = true
        super.mouseUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
            super.keyDown(with: event)
            return
        }
        let count = labels.count
        guard count > 0 else { return }
        switch event.keyCode {
        case 123: // left
            selectSegment(max(0, selectedSegment - 1), postAction: true)
        case 124: // right
            selectSegment(min(count - 1, selectedSegment + 1), postAction: true)
        case 115: // home
            selectSegment(0, postAction: true)
        case 119: // end
            selectSegment(count - 1, postAction: true)
        default:
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let enabled = isEnabled
        let focused = isFocused && enabled
        let outer = bounds.insetBy(dx: 0.75, dy: 0.75)
        let radius = min(9, outer.height * 0.5)
        let track = NSBezierPath(roundedRect: outer, xRadius: radius, yRadius: radius)
        Theme.inactiveSurface.setFill()
        track.fill()
        (focused ? Theme.focusRing : Theme.borderSubtle).setStroke()
        track.lineWidth = focused ? 1.5 : 0.75
        track.stroke()

        guard !labels.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping

        for index in labels.indices {
            let label = effectiveLabel(at: index) ?? labels[index]
            let segment = segmentRect(at: index)
            let inset = NSRect(
                x: segment.minX + 2.25,
                y: segment.minY + 2.25,
                width: max(0, segment.width - 4.5),
                height: max(0, segment.height - 4.5)
            )
            let pill = NSBezierPath(
                roundedRect: inset,
                xRadius: min(6.5, inset.height * 0.5),
                yRadius: min(6.5, inset.height * 0.5)
            )
            let isSelected = index == selectedSegment
            let isPressed = pressedSegment == index && enabled
            let isHovered = hoveredSegment == index && enabled

            var textColor: NSColor = Theme.textSecondary
            var weight: NSFont.Weight = .medium

            if isSelected {
                if isPressed {
                    NSColor(hex: 0x9E1730).setFill()
                    pill.fill()
                } else {
                    let gradient = NSGradient(
                        starting: enabled ? Theme.raspberry : Theme.raspberryBorder,
                        ending: enabled ? Theme.raspberryDeepFill : Theme.raspberryBorder
                    )
                    gradient?.draw(in: pill, angle: -90)
                }
                Theme.raspberrySoft.withAlphaComponent(enabled ? 0.55 : 0.2).setStroke()
                pill.lineWidth = 0.6
                pill.stroke()
                textColor = enabled ? .white : NSColor.white.withAlphaComponent(0.55)
                weight = .semibold
            } else if isPressed {
                Theme.controlSurfacePressed.setFill()
                pill.fill()
                textColor = enabled ? Theme.textPrimary : Theme.textTertiary
            } else if isHovered {
                Theme.controlSurfaceHover.setFill()
                pill.fill()
                textColor = Theme.textPrimary
            } else if !enabled {
                textColor = Theme.textTertiary
            }

            let attrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 11.5, weight: weight),
                .foregroundColor: textColor,
                .paragraphStyle: paragraph
            ]
            let textSize = (label as NSString).size(withAttributes: attrs)
            let textRect = NSRect(
                x: segment.midX - textSize.width * 0.5,
                y: segment.midY - textSize.height * 0.5,
                width: textSize.width,
                height: textSize.height
            )
            (label as NSString).draw(in: textRect, withAttributes: attrs)
        }
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    override func drawFocusRingMask() {
        NSBezierPath(
            roundedRect: focusRingMaskBounds,
            xRadius: min(9, focusRingMaskBounds.height * 0.5),
            yRadius: min(9, focusRingMaskBounds.height * 0.5)
        ).fill()
    }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        (0..<labels.count).map { index -> NSAccessibilityElement in
            let element = NSAccessibilityElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.radioButton)
            element.setAccessibilityLabel(
                index < segmentAccessibilityLabels.count ? segmentAccessibilityLabels[index] : labels[index]
            )
            element.setAccessibilityValue(index == selectedSegment ? 1 : 0)
            element.setAccessibilitySelected(index == selectedSegment)
            element.setAccessibilityEnabled(isEnabled)
            return element
        }
    }

    override func accessibilityValue() -> Any? {
        labels.indices.contains(selectedSegment) ? effectiveLabel(at: selectedSegment) : nil
    }

    /// Testing/preview hook to render hovering without synthetic mouse events.
    func setHoveredSegmentForPreview(_ index: Int?) {
        hoveredSegment = index
        needsDisplay = true
    }

    /// Testing/preview hook to render a pressed segment without synthetic mouse events.
    func setPressedSegmentForPreview(_ index: Int?) {
        pressedSegment = index
        needsDisplay = true
    }
}

// MARK: - Custom range popover

enum CustomRangePreset: Int, CaseIterable {
    case days14 = 14
    case days60 = 60
    case days180 = 180
    case year = 365

    var title: String {
        switch self {
        case .days14: return "14D"
        case .days60: return "60D"
        case .days180: return "180D"
        case .year: return "1Y"
        }
    }
}

final class CustomRangePanelView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        Theme.surface.setFill()
        path.fill()
        Theme.border.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// Dark popover editor for a custom last-N-days Overview range.
final class CustomRangePopoverController: NSViewController, NSTextFieldDelegate {
    let maxDays: Int
    let initialDays: Int
    let daysField = NSTextField()
    let stepper = NSStepper()
    let hintLabel = NSTextField(labelWithString: "")
    let applyButton = AccentButton(title: "Apply")
    let cancelButton = AccentButton(title: "Cancel")
    private(set) var presetButtons: [AccentButton] = []
    var onApply: ((Int) -> Void)?
    var onCancel: (() -> Void)?

    static let panelSize = NSSize(width: 304, height: 236)

    init(maxDays: Int, initialDays: Int) {
        self.maxDays = max(1, maxDays)
        let clampedInitial = Self.clampDays(initialDays, maxDays: self.maxDays)
        self.initialDays = clampedInitial
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = Self.panelSize
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func clampDays(_ days: Int, maxDays: Int) -> Int {
        min(max(1, days), max(1, maxDays))
    }

    override func loadView() {
        let panel = CustomRangePanelView(frame: NSRect(origin: .zero, size: Self.panelSize))
        panel.wantsLayer = true
        panel.setAccessibilityRole(.group)
        panel.setAccessibilityLabel("Custom range")
        view = panel

        let titleLabel = NSTextField(labelWithString: "Custom range")
        titleLabel.font = FontSupport.system(size: 13.5, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.setAccessibilityRole(.staticText)

        let subtitleLabel = NSTextField(labelWithString: "Show the last N days ending at the latest recorded date.")
        subtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.maximumNumberOfLines = 2
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let prefixLabel = NSTextField(labelWithString: "Last")
        prefixLabel.font = FontSupport.system(size: 12, weight: .regular)
        prefixLabel.textColor = Theme.textSecondary
        let suffixLabel = NSTextField(labelWithString: "days")
        suffixLabel.font = FontSupport.system(size: 12, weight: .regular)
        suffixLabel.textColor = Theme.textSecondary

        daysField.stringValue = "\(initialDays)"
        daysField.isBordered = false
        daysField.drawsBackground = true
        daysField.backgroundColor = Theme.inactiveSurface
        daysField.textColor = Theme.textPrimary
        daysField.font = FontSupport.monospacedDigit(size: 13.5, weight: .semibold)
        daysField.alignment = .center
        daysField.focusRingType = .none
        daysField.wantsLayer = true
        daysField.layer?.cornerRadius = 7
        daysField.layer?.cornerCurve = .continuous
        daysField.layer?.borderColor = Theme.border.cgColor
        daysField.layer?.borderWidth = 0.75
        daysField.layer?.masksToBounds = true
        daysField.delegate = self
        daysField.setAccessibilityLabel("Number of days")
        daysField.setAccessibilityHelp("Enter a value from 1 to \(maxDays) days.")
        daysField.translatesAutoresizingMaskIntoConstraints = false
        daysField.widthAnchor.constraint(equalToConstant: 66).isActive = true
        daysField.heightAnchor.constraint(equalToConstant: 28).isActive = true

        stepper.minValue = 1
        stepper.maxValue = Double(maxDays)
        stepper.increment = 1
        stepper.integerValue = initialDays
        stepper.valueWraps = false
        stepper.target = self
        stepper.action = #selector(stepperChanged(_:))
        stepper.setAccessibilityLabel("Days stepper")
        stepper.translatesAutoresizingMaskIntoConstraints = false

        let fieldRow = NSStackView(views: [prefixLabel, daysField, suffixLabel, stepper])
        fieldRow.orientation = .horizontal
        fieldRow.alignment = .centerY
        fieldRow.spacing = 7

        let presetsRow = NSStackView()
        presetsRow.orientation = .horizontal
        presetsRow.alignment = .centerY
        presetsRow.spacing = 6
        for preset in CustomRangePreset.allCases {
            let button = AccentButton(title: preset.title)
            button.tag = preset.rawValue
            button.target = self
            button.action = #selector(presetPressed(_:))
            button.toolTip = "Use the last \(preset.rawValue) days"
            button.setAccessibilityLabel("Use last \(preset.rawValue) days")
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
            presetButtons.append(button)
            presetsRow.addArrangedSubview(button)
        }

        hintLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        hintLabel.textColor = Theme.textTertiary
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cancelButton.activeStyle = false
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.toolTip = "Cancel custom range (Esc)"
        cancelButton.setAccessibilityLabel("Cancel custom range")
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.keyEquivalentModifierMask = []
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

        applyButton.activeStyle = true
        applyButton.target = self
        applyButton.action = #selector(applyPressed)
        applyButton.toolTip = "Apply custom range (Return)"
        applyButton.setAccessibilityLabel("Apply custom range")
        applyButton.keyEquivalent = "\r"
        applyButton.keyEquivalentModifierMask = []
        applyButton.translatesAutoresizingMaskIntoConstraints = false
        applyButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

        let buttonRow = NSStackView(views: [cancelButton, applyButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        let leftColumn = NSStackView(views: [titleLabel, subtitleLabel, fieldRow, presetsRow, hintLabel])
        leftColumn.orientation = .vertical
        leftColumn.alignment = .leading
        leftColumn.spacing = 8
        leftColumn.setCustomSpacing(2, after: titleLabel)
        leftColumn.translatesAutoresizingMaskIntoConstraints = false

        let root = NSStackView(views: [leftColumn, buttonRow])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 18),
            root.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -18),
            root.topAnchor.constraint(equalTo: panel.topAnchor, constant: 16),
            root.bottomAnchor.constraint(lessThanOrEqualTo: panel.bottomAnchor, constant: -14),
            leftColumn.widthAnchor.constraint(equalTo: root.widthAnchor),
            buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: leftColumn.widthAnchor)
        ])

        validateInput()
    }

    @objc private func stepperChanged(_ sender: NSStepper) {
        daysField.stringValue = "\(sender.integerValue)"
        validateInput()
    }

    @objc private func presetPressed(_ sender: NSButton) {
        let clamped = Self.clampDays(sender.tag, maxDays: maxDays)
        daysField.stringValue = "\(clamped)"
        stepper.integerValue = clamped
        validateInput()
        if sender.tag > maxDays {
            hintLabel.stringValue = "Clamped to \(maxDays) days (available history)."
            hintLabel.textColor = Theme.textTertiary
        }
    }

    @objc private func applyPressed() {
        guard let days = validateInput() else { return }
        onApply?(days)
    }

    @objc private func cancelPressed() {
        onCancel?()
    }

    func controlTextDidChange(_ obj: Notification) {
        validateInput()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === daysField,
              commandSelector == #selector(NSResponder.insertNewline(_:)) else {
            return false
        }
        applyPressed()
        return true
    }

    /// Validates the current text, updates the hint and Apply availability,
    /// and returns the clamped day count when valid.
    @discardableResult
    func validateInput() -> Int? {
        let rawText = daysField.stringValue
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            hintLabel.stringValue = "Enter a number of days."
            hintLabel.textColor = NSColor(hex: 0xFF9B8B)
            stepper.isEnabled = false
            applyButton.isEnabled = false
            applyButton.activeStyle = false
            return nil
        }
        guard let raw = Int(trimmed), raw >= 1 else {
            hintLabel.stringValue = "Enter at least 1 day."
            hintLabel.textColor = NSColor(hex: 0xFF9B8B)
            stepper.isEnabled = false
            applyButton.isEnabled = false
            applyButton.activeStyle = false
            return nil
        }
        let clamped = Self.clampDays(raw, maxDays: maxDays)
        stepper.isEnabled = true
        stepper.integerValue = clamped
        applyButton.isEnabled = true
        applyButton.activeStyle = true
        if raw > maxDays {
            hintLabel.stringValue = "Clamped to \(maxDays) days (available history)."
            hintLabel.textColor = Theme.raspberryDeep
            daysField.setAccessibilityValue("\(raw), clamped to \(maxDays)")
        } else {
            hintLabel.stringValue = "Last \(clamped) day\(clamped == 1 ? "" : "s") · 1–\(maxDays) available"
            hintLabel.textColor = Theme.textTertiary
            daysField.setAccessibilityValue("\(raw)")
        }
        return clamped
    }
}
