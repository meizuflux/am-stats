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

// MARK: - Range segmented/pill control

/// Custom-drawn `NSSegmentedControl` replacement for the Overview range pills.
/// Keeps the `NSSegmentedControl` API (`selectedSegment`, target/action) while
/// rendering a dark inset track with an iris selected segment and custom focus ring.
final class UtilityRangeControl: NSSegmentedControl {
    let labels: [String]
    let segmentAccessibilityLabels: [String]
    private(set) var hoveredSegment: Int?
    private(set) var pressedSegment: Int?
    private var hoverTrackingArea: NSTrackingArea?

    static let segmentWidth: CGFloat = 40
    static let controlHeight: CGFloat = 26

    init(labels: [String], accessibilityLabels: [String]) {
        self.labels = labels
        self.segmentAccessibilityLabels = accessibilityLabels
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

    override var intrinsicContentSize: NSSize {
        NSSize(
            width: CGFloat(max(1, labels.count)) * Self.segmentWidth,
            height: Self.controlHeight
        )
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
        let count = max(1, labels.count)
        let width = bounds.width / CGFloat(count)
        return NSRect(
            x: CGFloat(index) * width,
            y: 0,
            width: width,
            height: bounds.height
        )
    }

    func segmentIndex(at point: NSPoint) -> Int? {
        guard bounds.contains(point), !labels.isEmpty else { return nil }
        let width = bounds.width / CGFloat(labels.count)
        guard width > 0 else { return nil }
        let index = min(labels.count - 1, max(0, Int(point.x / width)))
        return index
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
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let local = convert(next.locationInWindow, from: nil)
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
        let released = hoveredSegment
        pressedSegment = nil
        hoveredSegment = segmentIndex(at: convert(event.locationInWindow, from: nil))
        needsDisplay = true
        if let released, released == initial {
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

        for (index, label) in labels.enumerated() {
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
                    NSColor(hex: 0x3F2AA6).setFill()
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
        labels.indices.contains(selectedSegment) ? labels[selectedSegment] : nil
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
