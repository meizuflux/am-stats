import AppKit
import QuartzCore

// MARK: - Local high-contrast tokens (keeps shared InsightStyle untouched)

enum InsightsTone {
    static let canvas = InsightPalette.ivory
    static let surface = InsightPalette.surface
    static let cardBorder = Theme.border
    static let hairline = Theme.borderSubtle
    static let evidenceFill = Theme.surfaceSubtle
    static let comparisonFill = Theme.raspberryTint

    static let ink = InsightPalette.graphite
    static let secondary = NSColor(hex: 0xB3B3B8)
    static let tertiary = NSColor(hex: 0x9C9CA2)

    static let accent = InsightPalette.violet
    static let accentDeep = InsightPalette.violetDeep
    static let accentSoft = InsightPalette.violetSoft
    static let accentBorder = InsightPalette.violetBorder
    static let accentHover = NSColor(hex: 0xDB2946)
    static let accentPressed = NSColor(hex: 0xB71E37)

    static let partialBg = NSColor(hex: 0x3A2B18)
    static let partialText = NSColor(hex: 0xF0B25E)
    static let partialBar = NSColor(hex: 0xE0A24A)
    static let completeBar = InsightPalette.violet
}

// MARK: - Crisp pill action button (properly padded icon + title)

final class InsightReplayButton: NSButton {
    enum Style {
        case primary
        case secondary
        case quiet
    }

    let style: Style
    private let symbolName: String?
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    init(title: String, symbolName: String? = nil, style: Style = .primary) {
        self.style = style
        self.symbolName = symbolName
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        font = InsightType.system(style == .quiet ? 12 : 12.5, .semibold)
        if let symbolName {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        }
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var hPad: CGFloat {
        switch style {
        case .primary: return 15
        case .secondary: return 13
        case .quiet: return 9
        }
    }

    private var buttonHeight: CGFloat {
        switch style {
        case .primary: return 34
        case .secondary: return 30
        case .quiet: return 26
        }
    }

    private var iconGap: CGFloat { 6 }

    private func measuredIconSize() -> NSSize {
        guard let image else { return .zero }
        let s = image.size
        guard s.width > 0, s.height > 0 else { return NSSize(width: 11, height: 11) }
        let target: CGFloat = 11.5
        let scale = min(target / s.width, target / s.height)
        return NSSize(width: ceil(s.width * scale), height: ceil(s.height * scale))
    }

    private func measuredTitleSize() -> NSSize {
        let f = font ?? InsightType.system(12.5, .semibold)
        let attr = NSAttributedString(string: title, attributes: [.font: f])
        let size = attr.size()
        return NSSize(width: ceil(size.width), height: ceil(f.ascender - f.descender))
    }

    override var intrinsicContentSize: NSSize {
        let titleSize = measuredTitleSize()
        let iconSize = measuredIconSize()
        let inner = titleSize.width + (iconSize.width > 0 ? iconSize.width + iconGap : 0)
        return NSSize(width: max(style == .quiet ? 52 : 76, inner + hPad * 2), height: buttonHeight)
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
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: style == .quiet ? 7 : 9, yRadius: style == .quiet ? 7 : 9).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted ?? false
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius: CGFloat = style == .quiet ? 7 : 9
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

        let fg: NSColor
        switch style {
        case .primary:
            let bg: NSColor
            if !isEnabled {
                bg = InsightsTone.accent.withAlphaComponent(0.38)
                fg = NSColor.white.withAlphaComponent(0.85)
            } else if pressed {
                bg = InsightsTone.accentPressed
                fg = .white
            } else if hovering {
                bg = InsightsTone.accentHover
                fg = .white
            } else {
                bg = InsightsTone.accent
                fg = .white
            }
            bg.setFill()
            path.fill()
        case .secondary:
            let bg: NSColor = !isEnabled ? InsightsTone.evidenceFill : (pressed ? InsightsTone.accentSoft : (hovering ? InsightsTone.accentSoft.withAlphaComponent(0.65) : InsightsTone.surface))
            let stroke: NSColor = hovering && isEnabled ? InsightsTone.accentBorder : InsightsTone.cardBorder
            bg.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = 0.75
            path.stroke()
            fg = isEnabled ? InsightsTone.accentDeep : InsightsTone.tertiary
        case .quiet:
            if pressed || (hovering && isEnabled) {
                (pressed ? InsightsTone.accentSoft : InsightsTone.accentSoft.withAlphaComponent(0.55)).setFill()
                path.fill()
            }
            fg = isEnabled ? InsightsTone.accentDeep : InsightsTone.tertiary
        }

        let iconSize = measuredIconSize()
        let titleSize = measuredTitleSize()
        let contentW = titleSize.width + (iconSize.width > 0 ? iconSize.width + iconGap : 0)
        var x = rect.midX - contentW * 0.5

        if let image, iconSize.width > 0 {
            let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            let configured = image.withSymbolConfiguration(config) ?? image
            let tinted = configured.copy() as? NSImage ?? configured
            tinted.isTemplate = true
            let iconRect = NSRect(x: x, y: rect.midY - iconSize.height * 0.5, width: iconSize.width, height: iconSize.height)
            NSGraphicsContext.saveGraphicsState()
            fg.set()
            tinted.draw(in: iconRect)
            if let ctx = NSGraphicsContext.current?.cgContext, let cg = tinted.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                ctx.clip(to: iconRect, mask: cg)
                ctx.setFillColor(fg.cgColor)
                ctx.fill(iconRect)
            }
            NSGraphicsContext.restoreGraphicsState()
            x += iconSize.width + iconGap
        }

        let f = font ?? InsightType.system(12.5, .semibold)
        let attr = NSAttributedString(string: title, attributes: [.font: f, .foregroundColor: fg])
        let textY = rect.midY - (f.ascender + f.descender) * 0.5
        let drawY = isFlipped ? rect.midY - titleSize.height * 0.5 - 0.5 : textY - titleSize.height * 0.5
        attr.draw(at: NSPoint(x: x, y: drawY))
    }
}

// MARK: - Filter pill button (reversible signal kind filter)

/// Wrap whole buttons instead of compressing their custom-drawn titles.
final class InsightFilterRow: NSView {
    override var isFlipped: Bool { true }
    private var rowHeight: CGFloat = 0

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: rowHeight)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let gap: CGFloat = 6
        var x: CGFloat = 0
        var y: CGFloat = 0
        var bottom: CGFloat = 0
        for button in subviews where !button.isHidden {
            let size = button.intrinsicContentSize
            if x > 0, x + size.width > bounds.width {
                x = 0
                y = bottom + gap
            }
            button.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            x += size.width + gap
            bottom = max(bottom, y + size.height)
        }
        if rowHeight != bottom {
            rowHeight = bottom
            invalidateIntrinsicContentSize()
        }
    }
}

final class InsightFilterPill: NSButton {
    let filterKey: String?
    var isSelectedPill = false { didSet { needsDisplay = true } }
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    init(title: String, filterKey: String?) {
        self.filterKey = filterKey
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        font = InsightType.system(11.5, .semibold)
        setAccessibilityLabel(filterKey == nil ? "Show all signal types" : "Filter by \(title)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let f = font ?? InsightType.system(11.5, .semibold)
        let w = ceil(NSAttributedString(string: title, attributes: [.font: f]).size().width)
        return NSSize(width: w + 20, height: 24)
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

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height * 0.5, yRadius: bounds.height * 0.5).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height * 0.5, yRadius: rect.height * 0.5)
        let fg: NSColor
        if isSelectedPill {
            InsightsTone.accent.setFill()
            path.fill()
            fg = .white
        } else {
            (hovering ? InsightsTone.accentSoft.withAlphaComponent(0.7) : InsightsTone.evidenceFill).setFill()
            path.fill()
            fg = InsightsTone.secondary
        }
        let f = font ?? InsightType.system(11.5, .semibold)
        let attr = NSAttributedString(string: title, attributes: [.font: f, .foregroundColor: fg])
        let size = attr.size()
        attr.draw(at: NSPoint(x: rect.midX - size.width * 0.5, y: rect.midY - size.height * 0.5 - 0.5))
    }
}

// MARK: - Thin coverage progress bar

final class InsightCoverageBarView: NSView {
    var fraction: Double = 0 {
        didSet {
            needsDisplay = true
            updateAccessibilityValue()
        }
    }
    var isPartial: Bool = false {
        didSet {
            needsDisplay = true
            updateAccessibilityValue()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Coverage")
        updateAccessibilityValue()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateAccessibilityValue() {
        let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
        setAccessibilityValue("\(percent)%\(isPartial ? ", partial" : "")")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 80, height: 4) }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: bounds.height * 0.5, yRadius: bounds.height * 0.5)
        InsightsTone.hairline.setFill()
        track.fill()

        let clamped = min(1, max(0, CGFloat(fraction)))
        guard clamped > 0.005 else { return }
        let fillW = max(bounds.height, bounds.width * clamped)
        let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, fillW), height: bounds.height)
        let fillColor: NSColor = (isPartial || clamped < 0.5) ? InsightsTone.partialBar : InsightsTone.completeBar
        fillColor.setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: bounds.height * 0.5, yRadius: bounds.height * 0.5).fill()
    }
}
