import AppKit

// MARK: - Compact Brand Mark (used in sidebar header)

final class BrandBadgeView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 24, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        let path = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let colors = [resolvedCGColor(Theme.raspberry), resolvedCGColor(Theme.raspberryDeepFill)] as CFArray
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: rect.height),
                end: CGPoint(x: rect.width, y: 0),
                options: []
            )
        }

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)

        let heights: [CGFloat] = [5, 11, 14, 8, 12]
        let spacing: CGFloat = 3.2
        let startX = rect.midX - (CGFloat(heights.count - 1) * spacing) * 0.5
        for (i, h) in heights.enumerated() {
            let x = startX + CGFloat(i) * spacing
            ctx.move(to: CGPoint(x: x, y: rect.midY - h * 0.5))
            ctx.addLine(to: CGPoint(x: x, y: rect.midY + h * 0.5))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Active Filter Chip (Clickable NSButton)

final class FilterChipButton: NSButton {
    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?
    private var artistTitle: String?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        bezelStyle = .inline
        focusRingType = .exterior
        layer?.cornerCurve = .continuous
        contentTintColor = Theme.raspberryDeep
        toolTip = "Clear artist filter (Esc)"
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setArtist(_ artist: String) {
        if artistTitle == artist { return }
        artistTitle = artist
        applyTitle()
    }

    private func applyTitle() {
        guard let artistTitle else { return }
        let attr = NSMutableAttributedString(
            string: "\(artistTitle)  ×",
            attributes: [
                .font: FontSupport.system(size: 11.5, weight: .semibold),
                .foregroundColor: Theme.raspberryDeep
            ]
        )
        attributedTitle = attr
        toolTip = "Clear artist filter: \(artistTitle) (Esc)"
        setAccessibilityLabel("Clear artist filter: \(artistTitle)")
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 16, height: max(22, base.height + 5))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
    }

    private func updateAppearance() {
        let background: NSColor
        let border: NSColor
        if isPressed {
            background = Theme.raspberryBorder.withAlphaComponent(0.9)
            border = Theme.raspberryDeep.withAlphaComponent(0.55)
        } else if isHovered {
            background = Theme.raspberryTint.withAlphaComponent(0.78)
            border = Theme.raspberryBorder
        } else {
            background = Theme.raspberryTint
            border = Theme.raspberryBorder.withAlphaComponent(0.85)
        }
        let appearance = effectiveAppearance
        layer?.backgroundColor = appearance.resolvedCGColor(background)
        layer?.borderColor = appearance.resolvedCGColor(border)
        layer?.borderWidth = 0.75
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
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
        super.mouseDown(with: event)
        isPressed = false
        updateAppearance()
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    override func drawFocusRingMask() {
        NSBezierPath(
            roundedRect: focusRingMaskBounds,
            xRadius: focusRingMaskBounds.height * 0.5,
            yRadius: focusRingMaskBounds.height * 0.5
        ).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: - Quiet Action Button

final class AccentButton: NSButton {
    var activeStyle = false {
        didSet { if oldValue != activeStyle { updateAppearance() } }
    }

    override var title: String {
        didSet { updateAppearance() }
    }

    override var isEnabled: Bool {
        didSet { if oldValue != isEnabled { updateAppearance() } }
    }

    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        focusRingType = .exterior
        self.title = title
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: max(48, base.width + 16), height: 26)
    }

    private func updateAppearance() {
        let appearance = effectiveAppearance
        let color: NSColor
        if isEnabled && activeStyle {
            color = Theme.raspberryDeep
            let highlight = isPressed || isHovered
            let background = isPressed
                ? Theme.raspberryBorder.withAlphaComponent(0.85)
                : highlight ? Theme.raspberryTint.withAlphaComponent(0.78) : Theme.raspberryTint
            layer?.backgroundColor = appearance.resolvedCGColor(background)
            layer?.borderColor = appearance.resolvedCGColor(Theme.raspberryBorder)
            layer?.borderWidth = 0.75
        } else if isEnabled {
            color = Theme.textSecondary
            let background: NSColor = isPressed
                ? Theme.controlSurfacePressed
                : isHovered ? Theme.controlSurfaceHover : NSColor.clear
            layer?.backgroundColor = appearance.resolvedCGColor(background)
            layer?.borderColor = isHovered
                ? appearance.resolvedCGColor(Theme.borderSubtle)
                : NSColor.clear.cgColor
            layer?.borderWidth = isHovered ? 0.5 : 0
        } else {
            color = Theme.textTertiary
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: FontSupport.system(size: 12, weight: activeStyle && isEnabled ? .semibold : .medium),
                .foregroundColor: color
            ]
        )
        invalidateIntrinsicContentSize()
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        Motion.pressFeedback(self, pressed: flag)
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
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
        super.mouseDown(with: event)
        isPressed = false
        updateAppearance()
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    override func drawFocusRingMask() {
        NSBezierPath(
            roundedRect: focusRingMaskBounds,
            xRadius: 7,
            yRadius: 7
        ).fill()
    }

    override func resetCursorRects() {
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}

/// Thin 1px horizontal or vertical hairline separator.
final class HairlineView: NSView {
    enum Axis { case horizontal, vertical }
    private let axis: Axis
    private let color: NSColor

    init(axis: Axis, color: NSColor = Theme.hairline) {
        self.axis = axis
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        applyAppearance()
        translatesAutoresizingMaskIntoConstraints = false
        if axis == .horizontal {
            heightAnchor.constraint(equalToConstant: 1).isActive = true
        } else {
            widthAnchor.constraint(equalToConstant: 1).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyAppearance() {
        layer?.backgroundColor = effectiveAppearance.resolvedCGColor(color)
    }
}
