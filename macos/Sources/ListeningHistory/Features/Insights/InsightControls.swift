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

// MARK: - Period menu button (properly padded chevron)

final class InsightPeriodPickerButton: NSButton {
    struct InsightPeriodMenuItem {
        let key: String
        let title: String
        let selected: Bool
    }

    var onSelect: ((String) -> Void)?
    var menuItems: [InsightPeriodMenuItem] = []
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

// MARK: - Compact historical period timeline chip

final class InsightTimelineChip: NSButton {
    let periodKey: String
    let hasSignals: Bool
    let isPartial: Bool
    let isYear: Bool
    var isCurrent = false { didSet { needsDisplay = true; setAccessibilitySelected(isCurrent) } }
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    init(period: ReplayPeriod, signalCount: Int) {
        self.periodKey = period.key
        self.hasSignals = signalCount > 0
        self.isPartial = period.partial
        self.isYear = InsightPresentation.isYearKey(period.key)
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        setButtonType(.momentaryChange)
        let shortTitle: String = {
            if isYear { return period.key }
            let parts = period.key.split(separator: "-")
            if parts.count == 2, let m = Int(parts[1]), (1...12).contains(m) {
                return "\(CivilDate.monthNames[m - 1]) ’\(parts[0].suffix(2))"
            }
            return InsightPresentation.periodTitle(for: period.key)
        }()
        self.title = shortTitle
        font = InsightType.system(11, isYear ? .bold : .medium)
        let partialNote = period.partial ? ", partial" : ""
        let countNote = signalCount == 0 ? "no insights" : "\(signalCount) \(signalCount == 1 ? "insight" : "insights")"
        let span = InsightPresentation.rangeLabel(for: period)
        toolTip = "\(InsightPresentation.periodTitle(for: period.key)) (\(span))\(partialNote) · \(countNote)"
        setAccessibilityLabel("\(InsightPresentation.periodTitle(for: period.key))\(partialNote), \(countNote)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let f = font ?? InsightType.system(11, .medium)
        let w = ceil(NSAttributedString(string: title, attributes: [.font: f]).size().width)
        return NSSize(width: w + (hasSignals ? 24 : 16), height: 24)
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
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        let fg: NSColor
        if isCurrent {
            InsightsTone.accentSoft.setFill()
            path.fill()
            InsightsTone.accentBorder.setStroke()
            path.lineWidth = 1
            path.stroke()
            fg = InsightsTone.accentDeep
        } else {
            let bg: NSColor = hovering ? InsightsTone.accentSoft.withAlphaComponent(0.5) : (isYear ? InsightsTone.evidenceFill : NSColor.clear)
            bg.setFill()
            path.fill()
            fg = hasSignals ? InsightsTone.secondary : InsightsTone.tertiary
        }

        let f = InsightType.system(11, isCurrent || isYear ? .semibold : .medium)
        let attr = NSAttributedString(string: title, attributes: [.font: f, .foregroundColor: fg])
        let size = attr.size()
        let dotSpace: CGFloat = hasSignals ? 9 : 0
        let startX = rect.midX - (size.width + dotSpace) * 0.5
        attr.draw(at: NSPoint(x: startX, y: rect.midY - size.height * 0.5 - 0.5))

        if hasSignals {
            let dotColor: NSColor = isPartial ? InsightsTone.partialBar : (isCurrent ? InsightsTone.accent : InsightsTone.accent.withAlphaComponent(0.75))
            let dotRect = NSRect(x: startX + size.width + 4, y: rect.midY - 2.5, width: 5, height: 5)
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }
}

// MARK: - Horizontal chip strip

final class InsightTimelineScrollView: NSScrollView {
    weak var selectedChip: NSView?
    private var previousWidth: CGFloat = 0

    override func layout() {
        super.layout()
        let width = contentView.bounds.width
        guard width > 0, width != previousWidth else { return }
        previousWidth = width
        revealSelection()
    }

    func revealSelection() {
        guard let chip = selectedChip, let documentView, chip.bounds.width > 0 else { return }
        let rect = chip.convert(chip.bounds, to: documentView)
        documentView.scrollToVisible(rect.insetBy(dx: -8, dy: 0))
        reflectScrolledClipView(contentView)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let document = documentView,
              document.frame.width > contentView.bounds.width + 1 else {
            super.scrollWheel(with: event)
            return
        }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        guard abs(dy) > abs(dx), abs(dy) > 0 else {
            super.scrollWheel(with: event)
            return
        }
        let clip = contentView
        let maxX = max(0, document.frame.width - clip.bounds.width)
        let amount = event.hasPreciseScrollingDeltas ? dy : dy * 12
        let next = min(max(0, clip.bounds.origin.x - amount), maxX)
        clip.scroll(to: NSPoint(x: next, y: clip.bounds.origin.y))
        reflectScrolledClipView(clip)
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
