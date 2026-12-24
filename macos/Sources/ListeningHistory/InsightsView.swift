import AppKit
import QuartzCore

// MARK: - Local high-contrast tokens (keeps shared InsightStyle untouched)

private enum InsightsTone {
    static let canvas = InsightPalette.ivory
    static let surface = InsightPalette.surface
    static let cardBorder = NSColor(hex: 0x35353E)
    static let hairline = NSColor(hex: 0x2C2C35)
    static let evidenceFill = NSColor(hex: 0x24242B)
    static let comparisonFill = NSColor(hex: 0x2A2442)

    static let ink = InsightPalette.graphite
    static let secondary = NSColor(hex: 0xB3B1BD)
    static let tertiary = NSColor(hex: 0x9C9AA8)

    static let accent = InsightPalette.violet
    static let accentDeep = InsightPalette.violetDeep
    static let accentSoft = InsightPalette.violetSoft
    static let accentBorder = InsightPalette.violetBorder
    static let accentHover = NSColor(hex: 0x5E45E0)
    static let accentPressed = NSColor(hex: 0x533BC9)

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

private final class InsightFilterPill: NSButton {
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

private final class InsightTimelineChip: NSButton {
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

private final class InsightCoverageBarView: NSView {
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

// MARK: - Insight card

final class InsightCardView: InsightSurfaceView {
    let insight: ListeningInsight
    let rank: Int
    let openButton = InsightReplayButton(title: "Open Replay", symbolName: "play.fill", style: .secondary)
    var onOpenReplay: ((ListeningInsight) -> Void)?

    private let presentation: InsightPresentationPayload?
    private let rankBadge: InsightBadgeLabel
    private let kindBadge: InsightBadgeLabel
    private let signalBadge: InsightBadgeLabel
    private let accentBar = NSView()
    let titleLabel: NSTextField
    let contextLabel: NSTextField
    let detailLabel: NSTextField
    let evidenceLabel: NSTextField
    let methodologyLabel: NSTextField
    let comparisonView: NSView?
    let comparisonLabel: NSTextField?
    let disclosureButton = InsightDisclosureButton()
    let disclosurePanel = NSView()
    let driversStack = NSStackView()
    private(set) var metricsView: NSView?
    private(set) var heroView: NSView?
    private(set) var visualView: NSView?
    private(set) var metalComparisonView: InsightMetalComparisonView?
    let artistsView: NSView?

    init(insight: ListeningInsight, rank: Int, periodIsPartial: Bool = false) {
        self.insight = insight
        self.rank = rank
        let presentation = insight.presentation
        self.presentation = presentation
        let headline = presentation?.statement ?? insight.title
        let kicker = presentation?.kicker ?? InsightPresentation.kindLabel(insight.kind)

        rankBadge = InsightBadgeLabel(
            text: "#\(rank)",
            textColor: rank == 1 ? .white : InsightCardTone.accentDeep,
            background: rank == 1 ? InsightCardTone.accent : InsightCardTone.accentSoft,
            font: InsightType.digits(10.5, .bold),
            horizontalInset: 8, verticalInset: 3.5
        )
        kindBadge = InsightBadgeLabel(
            text: kicker,
            textColor: InsightCardTone.accentDeep,
            background: InsightCardTone.accentSoft.withAlphaComponent(0.75)
        )
        let signalText = InsightPresentation.signalLabel(for: insight.score)
        signalBadge = InsightBadgeLabel(
            text: "● \(signalText)",
            textColor: insight.score >= 55 ? InsightCardTone.positiveInk : InsightCardTone.secondary,
            background: insight.score >= 55 ? InsightCardTone.positiveFill : InsightCardTone.neutralFill,
            font: InsightType.system(10.5, .semibold),
            horizontalInset: 8, verticalInset: 3.5
        )

        titleLabel = NSTextField(labelWithString: headline)
        contextLabel = NSTextField(labelWithString: presentation?.context ?? "")
        detailLabel = NSTextField(wrappingLabelWithString: insight.detail)
        evidenceLabel = NSTextField(wrappingLabelWithString: InsightPresentation.humanizedEvidence(
            InsightPresentation.displayEvidence(insight.evidence, periodIsPartial: periodIsPartial)
        ))
        methodologyLabel = NSTextField(wrappingLabelWithString: InsightPresentation.methodologyText(for: insight.kind))

        if presentation == nil,
           let comparison = InsightPresentation.displayComparison(insight.comparison, periodIsPartial: periodIsPartial) {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 9
            box.layer?.cornerCurve = .continuous
            box.translatesAutoresizingMaskIntoConstraints = false
            let bar = NSView()
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 1.5
            bar.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(wrappingLabelWithString: comparison)
            label.font = InsightType.system(12, .medium)
            label.textColor = InsightCardTone.accentDeep
            label.maximumNumberOfLines = 0
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(bar)
            box.addSubview(label)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
                bar.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
                bar.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
                bar.widthAnchor.constraint(equalToConstant: 3),
                label.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 9),
                label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
                label.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
                label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14)
            ])
            comparisonView = box
            comparisonLabel = label
        } else {
            comparisonView = nil
            comparisonLabel = nil
        }

        let shareLikeArtistRows = presentation?.visual?.type == "share"
            && (presentation?.visual?.segments?.filter { $0.label != "Everyone else" }.count ?? 0) >= 3
        if !shareLikeArtistRows,
           let artists = presentation?.artists, let movers = artists.movers, !movers.isEmpty {
            artistsView = InsightArtistComparisonView(comparison: artists)
        } else {
            artistsView = nil
        }

        super.init(frame: .zero)
        cornerRadius = 16
        borderColor = InsightsTone.cardBorder
        borderWidth = 0.5
        fillColor = InsightsTone.surface
        shadowOpacity = rank == 1 ? 0.05 : 0.03

        if rank == 1 {
            accentBar.wantsLayer = true
            accentBar.layer?.cornerRadius = 1.5
            accentBar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(accentBar)
            NSLayoutConstraint.activate([
                accentBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
                accentBar.topAnchor.constraint(equalTo: topAnchor, constant: 18),
                accentBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
                accentBar.widthAnchor.constraint(equalToConstant: 3)
            ])
        }

        rankBadge.translatesAutoresizingMaskIntoConstraints = false
        kindBadge.translatesAutoresizingMaskIntoConstraints = false
        kindBadge.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        signalBadge.translatesAutoresizingMaskIntoConstraints = false
        signalBadge.setContentHuggingPriority(.required, for: .horizontal)
        signalBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        signalBadge.toolTip = InsightPresentation.signalExplanation(for: insight.score)
        signalBadge.setAccessibilityLabel("Signal strength: \(signalText). \(InsightPresentation.signalExplanation(for: insight.score))")
        signalBadge.setAccessibilityElement(true)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(rankBadge)
        topRow.addSubview(kindBadge)
        topRow.addSubview(signalBadge)

        titleLabel.font = InsightType.system(18, .semibold)
        titleLabel.textColor = InsightCardTone.ink
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        contextLabel.font = InsightType.system(11.5, .medium)
        contextLabel.textColor = InsightCardTone.tertiary
        contextLabel.lineBreakMode = .byWordWrapping
        contextLabel.maximumNumberOfLines = 0
        contextLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contextLabel.isHidden = (presentation?.context ?? "").isEmpty

        detailLabel.font = InsightType.system(11.5, .regular)
        detailLabel.textColor = InsightCardTone.secondary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        methodologyLabel.font = InsightType.system(11.5, .regular)
        methodologyLabel.textColor = InsightCardTone.secondary
        methodologyLabel.maximumNumberOfLines = 0
        methodologyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        evidenceLabel.font = InsightType.system(10.5, .regular)
        evidenceLabel.textColor = InsightCardTone.tertiary
        evidenceLabel.maximumNumberOfLines = 0
        evidenceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        driversStack.orientation = .vertical
        driversStack.alignment = .leading
        driversStack.spacing = 6
        driversStack.translatesAutoresizingMaskIntoConstraints = false

        disclosureButton.target = self
        disclosureButton.action = #selector(toggleDisclosure)
        disclosureButton.translatesAutoresizingMaskIntoConstraints = false

        let footerNote = NSTextField(labelWithString: "Inferred from local Replay history")
        footerNote.font = InsightType.system(11, .regular)
        footerNote.textColor = InsightCardTone.tertiary
        footerNote.lineBreakMode = .byTruncatingTail
        footerNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerNote.translatesAutoresizingMaskIntoConstraints = false

        let footerRow = NSView()
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        openButton.target = self
        openButton.action = #selector(openReplay)
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.setAccessibilityLabel("Open Replay for \(InsightPresentation.periodTitle(for: insight.period))")
        openButton.toolTip = "Open Replay at \(InsightPresentation.periodTitle(for: insight.period))"
        footerRow.addSubview(footerNote)
        footerRow.addSubview(disclosureButton)
        footerRow.addSubview(openButton)
        NSLayoutConstraint.activate([
            footerNote.leadingAnchor.constraint(equalTo: footerRow.leadingAnchor),
            footerNote.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            footerNote.trailingAnchor.constraint(lessThanOrEqualTo: disclosureButton.leadingAnchor, constant: -10),
            disclosureButton.leadingAnchor.constraint(greaterThanOrEqualTo: footerNote.trailingAnchor, constant: 10),
            disclosureButton.trailingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: -10),
            disclosureButton.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            openButton.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor),
            openButton.topAnchor.constraint(equalTo: footerRow.topAnchor),
            openButton.bottomAnchor.constraint(equalTo: footerRow.bottomAnchor)
        ])

        configureDisclosurePanel(includeDetail: presentation != nil)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        var arranged: [NSView] = [topRow, titleLabel]
        if presentation?.context?.isEmpty == false { arranged.append(contextLabel) }
        if let hero = buildHero(presentation) { arranged.append(hero) }
        if let comparisonView { arranged.append(comparisonView) }
        if let metrics = buildMetrics(presentation?.metrics ?? []) {
            metricsView = metrics
            arranged.append(metrics)
        }
        if let why = buildWhySection(presentation) { arranged.append(why) }
        if let artistsView {
            let divider = NSView()
            divider.wantsLayer = true
            divider.layer?.backgroundColor = resolvedCGColor(InsightCardTone.hairline)
            divider.translatesAutoresizingMaskIntoConstraints = false
            arranged.append(divider)
            arranged.append(artistsView)
        }
        arranged.append(footerRow)
        arranged.append(disclosurePanel)
        for view in arranged {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let hero = heroView {
            stack.setCustomSpacing(12, after: hero)
        }
        if let metrics = metricsView {
            stack.setCustomSpacing(13, after: metrics)
        }
        stack.setCustomSpacing(12, after: footerRow)
        addSubview(stack)

        let leadInset: CGFloat = rank == 1 ? 24 : 22
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadInset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),

            rankBadge.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            rankBadge.topAnchor.constraint(equalTo: topRow.topAnchor),
            rankBadge.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            kindBadge.leadingAnchor.constraint(equalTo: rankBadge.trailingAnchor, constant: 8),
            kindBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            signalBadge.leadingAnchor.constraint(greaterThanOrEqualTo: kindBadge.trailingAnchor, constant: 10),
            signalBadge.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            signalBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(buildAccessibilitySummary())
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Section builders

    private func buildHero(_ presentation: InsightPresentationPayload?) -> NSView? {
        guard let presentation else { return nil }
        let lead = makeHeroLead(presentation)
        let visual = presentation.visual
        let usesComparison = visual?.type == "comparison" && presentation.comparison != nil
        if usesComparison, let comparison = presentation.comparison {
            let bars: NSView
            if let model = InsightComparisonModel(comparison: comparison), InsightMetalRuntime.isAvailable {
                let metal = InsightMetalComparisonView(comparison: comparison, model: model)
                metalComparisonView = metal
                bars = metal
            } else {
                bars = InsightComparisonBarsView(comparison: comparison)
            }
            visualView = bars
            if let lead {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = 18
                row.translatesAutoresizingMaskIntoConstraints = false
                row.addArrangedSubview(lead)
                row.addArrangedSubview(bars)
                lead.setContentHuggingPriority(.required, for: .horizontal)
                lead.setContentCompressionResistancePriority(.required, for: .horizontal)
                let maxLead = lead.widthAnchor.constraint(lessThanOrEqualToConstant: 220)
                maxLead.priority = .defaultHigh
                maxLead.isActive = true
                NSLayoutConstraint.activate([
                    bars.widthAnchor.constraint(greaterThanOrEqualToConstant: 220)
                ])
                heroView = row
                return row
            }
            heroView = bars
            return bars
        }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let lead {
            stack.addArrangedSubview(lead)
            if lead is InsightStatHeroView {
                lead.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            } else {
                lead.setContentHuggingPriority(.required, for: .horizontal)
                lead.setContentCompressionResistancePriority(.required, for: .horizontal)
                lead.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
            }
        }
        if let visual, let content = buildVisualContent(visual, comparison: presentation.comparison) {
            if let caption = visual.caption, !caption.isEmpty {
                let captionLabel = NSTextField(labelWithString: caption)
                captionLabel.font = InsightType.system(11.5, .medium)
                captionLabel.textColor = InsightCardTone.tertiary
                captionLabel.lineBreakMode = .byTruncatingTail
                captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                stack.addArrangedSubview(captionLabel)
                captionLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(content)
            content.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            visualView = content
        }
        guard !stack.arrangedSubviews.isEmpty else { return nil }
        heroView = stack
        return stack
    }

    private func makeHeroLead(_ presentation: InsightPresentationPayload) -> NSView? {
        if let delta = presentation.delta, let text = delta.text {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 5
            let pill = InsightDeltaPill(text: text, direction: delta.direction, style: .hero, caption: delta.caption)
            stack.addArrangedSubview(pill)
            if let caption = delta.caption, !caption.isEmpty {
                let captionLabel = NSTextField(labelWithString: caption)
                captionLabel.font = InsightType.system(11.5, .medium)
                captionLabel.textColor = InsightCardTone.secondary
                captionLabel.lineBreakMode = .byTruncatingTail
                captionLabel.setContentHuggingPriority(.required, for: .horizontal)
                captionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
                stack.addArrangedSubview(captionLabel)
                captionLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
            }
            return stack
        }
        if let stat = presentation.stat, let value = stat.value, let label = stat.label {
            return InsightStatHeroView(value: value, label: label, caption: stat.caption)
        }
        return nil
    }

    private func buildVisualContent(_ visual: InsightVisual, comparison: InsightComparison?) -> NSView? {
        switch visual.type {
        case "comparison":
            guard let comparison else { return nil }
            if let model = InsightComparisonModel(comparison: comparison), InsightMetalRuntime.isAvailable {
                let metal = InsightMetalComparisonView(comparison: comparison, model: model)
                metalComparisonView = metal
                return metal
            }
            return InsightComparisonBarsView(comparison: comparison)
        case "bars":
            let bars = visual.bars ?? []
            return bars.isEmpty ? nil : InsightBarsView(bars: bars)
        case "share":
            let segments = visual.segments ?? []
            return segments.isEmpty ? nil : InsightShareView(segments: segments)
        case "day_strip":
            let days = visual.days ?? []
            return days.isEmpty ? nil : InsightDayStripView(days: days, caption: visual.caption)
        case "movement":
            let rows = visual.rows ?? []
            return rows.isEmpty ? nil : InsightMovementRowsView(rows: rows)
        default:
            return nil
        }
    }

    private func buildMetrics(_ metrics: [InsightMetric]) -> NSView? {
        let rows = InsightPresentation.metricRows(metrics)
        guard !rows.isEmpty else { return nil }
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 8
        container.translatesAutoresizingMaskIntoConstraints = false
        for rowMetrics in rows {
            let row = NSStackView(views: rowMetrics.map { InsightMetricTile(metric: $0) })
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.alignment = .top
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            container.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        }
        return container
    }

    private func buildWhySection(_ presentation: InsightPresentationPayload?) -> NSView? {
        if let drivers = presentation?.drivers, !drivers.isEmpty {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(InsightSectionLabel(text: "What stands out"))
            for text in drivers {
                let row = InsightDriverRow(text: text)
                row.translatesAutoresizingMaskIntoConstraints = false
                driversStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: driversStack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(driversStack)
            driversStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return stack
        }
        guard presentation == nil else { return nil }
        // Legacy archive fallback: show the recorded detail sentence rather than
        // raw key=value evidence.
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.addArrangedSubview(InsightSectionLabel(text: "What stands out"))
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(detailLabel)
        detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func configureDisclosurePanel(includeDetail: Bool) {
        disclosurePanel.wantsLayer = true
        disclosurePanel.layer?.cornerRadius = 10
        disclosurePanel.layer?.cornerCurve = .continuous
        disclosurePanel.layer?.borderWidth = 0.5
        disclosurePanel.translatesAutoresizingMaskIntoConstraints = false
        disclosurePanel.isHidden = true

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 7
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.addArrangedSubview(InsightSectionLabel(text: "How this is derived"))
        methodologyLabel.translatesAutoresizingMaskIntoConstraints = false
        inner.addArrangedSubview(methodologyLabel)
        methodologyLabel.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        if includeDetail {
            detailLabel.translatesAutoresizingMaskIntoConstraints = false
            inner.addArrangedSubview(detailLabel)
            detailLabel.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }
        let technicalHeader = InsightSectionLabel(text: "Technical details")
        inner.addArrangedSubview(technicalHeader)
        evidenceLabel.translatesAutoresizingMaskIntoConstraints = false
        inner.addArrangedSubview(evidenceLabel)
        evidenceLabel.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        disclosurePanel.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: disclosurePanel.leadingAnchor, constant: 13),
            inner.trailingAnchor.constraint(equalTo: disclosurePanel.trailingAnchor, constant: -13),
            inner.topAnchor.constraint(equalTo: disclosurePanel.topAnchor, constant: 11),
            inner.bottomAnchor.constraint(equalTo: disclosurePanel.bottomAnchor, constant: -12)
        ])
    }

    // MARK: Disclosure + actions

    @objc private func toggleDisclosure() {
        let expanded = !disclosureButton.isExpanded
        disclosureButton.isExpanded = expanded
        disclosurePanel.isHidden = !expanded
        needsLayout = true
        superview?.needsLayout = true
    }

    @objc private func openReplay() {
        onOpenReplay?(insight)
    }

    // MARK: Metal comparison transitions

    var visibleComparisonFractions: InsightComparisonFractions? {
        guard let metalComparisonView, metalComparisonView.isVisibleOnScreen else { return nil }
        return metalComparisonView.displayedFractions
    }

    func applyComparisonMorph(from fractions: InsightComparisonFractions?, animated: Bool) {
        guard let metalComparisonView,
              let comparison = presentation?.comparison,
              let model = InsightComparisonModel(comparison: comparison) else { return }
        metalComparisonView.update(
            comparison: comparison,
            model: model,
            morphFrom: fractions,
            animated: animated
        )
    }

    // MARK: Accessibility

    private func buildAccessibilitySummary() -> String {
        var parts: [String] = ["Insight \(rank)"]
        parts.append(titleLabel.stringValue)
        if let presentation {
            if let context = presentation.context, !context.isEmpty { parts.append(context) }
            parts.append("Signal strength: \(InsightPresentation.signalLabel(for: insight.score))")
            if let delta = presentation.delta, let text = delta.text {
                parts.append("\(InsightPresentation.directionAccessibilityLabel(delta.direction)) \(text)\(delta.caption.map { ", \($0)" } ?? "")")
            }
            if let stat = presentation.stat, let value = stat.value {
                parts.append("\(stat.label ?? ""): \(value)\(stat.caption.map { ", \($0)" } ?? "")")
            }
            if let comparison = presentation.comparison {
                parts.append("\(comparison.current?.label ?? "Current") \(comparison.current?.valueText ?? ""), compared with \(comparison.prior?.label ?? "prior") \(comparison.prior?.valueText ?? "")")
            }
            for metric in presentation.metrics ?? [] {
                var text = "\(metric.label ?? ""): \(metric.value ?? "")"
                if let delta = metric.deltaText, !delta.isEmpty { text += ", \(InsightPresentation.directionAccessibilityLabel(metric.direction)) \(delta)" }
                if let caption = metric.caption, !caption.isEmpty { text += ", \(caption)" }
                parts.append(text)
            }
            if let drivers = presentation.drivers, !drivers.isEmpty {
                parts.append("What stands out: \(drivers.joined(separator: " "))")
            }
            if let artists = presentation.artists, let movers = artists.movers, !movers.isEmpty {
                parts.append("Artist comparison, \(artists.title ?? "artists"): \(movers.map { InsightArtistMoverRowView.spokenLabel(for: $0) }.joined(separator: "; "))")
            }
        } else {
            parts.append(insight.detail)
            if let comparison = comparisonLabel?.stringValue, !comparison.isEmpty { parts.append(comparison) }
            let humanEvidence = InsightPresentation.humanizedEvidence(insight.evidence)
            if humanEvidence != "Recorded from your local Replay archive." {
                parts.append(humanEvidence)
            }
        }
        parts.append("Activate How this is derived for methodology and technical details.")
        return parts.joined(separator: ". ")
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        accentBar.layer?.backgroundColor = resolvedCGColor(InsightCardTone.accent)
        comparisonView?.setLayerBackground(InsightCardTone.accentSoft)
        comparisonView?.subviews.first?.setLayerBackground(InsightCardTone.accent.withAlphaComponent(0.72))
        disclosurePanel.setLayerBackground(NSColor(hex: 0x1F1F27))
        disclosurePanel.setLayerBorder(NSColor(hex: 0x2E2E38))
        for row in driversStack.arrangedSubviews {
            (row as? InsightDriverRow)?.refreshAppearance()
        }
    }
}

// MARK: - Coverage card

final class InsightMetricView: NSView {
    private let captionLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let barView: InsightCoverageBarView?

    init(caption: String, value: String, showBar: Bool = false) {
        self.barView = showBar ? InsightCoverageBarView() : nil
        super.init(frame: .zero)
        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightsTone.tertiary,
            .kern: 0.75
        ])
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.font = InsightType.digits(19, .semibold)
        valueLabel.textColor = InsightsTone.ink
        valueLabel.stringValue = value
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var views: [NSView] = [captionLabel, valueLabel]
        if let barView {
            barView.translatesAutoresizingMaskIntoConstraints = false
            views.append(barView)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
        ])
        if let barView {
            barView.setAccessibilityLabel("\(caption) coverage")
            // The bar's width tracks the tile proportionally; its intrinsic 80pt
            // width must not impose a minimum width on the whole metrics row.
            barView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            barView.setContentHuggingPriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                barView.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.72),
                barView.heightAnchor.constraint(equalToConstant: 4)
            ])
        }
        setAccessibilityLabel("\(caption), \(value)")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(caption: String, value: String, barFraction: Double? = nil, isPartial: Bool = false) {
        captionLabel.attributedStringValue = NSAttributedString(string: caption.uppercased(), attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightsTone.tertiary,
            .kern: 0.75
        ])
        valueLabel.stringValue = value
        if let barFraction, let barView {
            barView.setAccessibilityLabel("\(caption) coverage")
            barView.fraction = barFraction
            barView.isPartial = isPartial
        }
        setAccessibilityLabel("\(caption), \(value)")
    }
}

final class InsightCoverageCard: InsightSurfaceView {
    let periodLabel = NSTextField(labelWithString: "")
    let rangeLabel = NSTextField(labelWithString: "")
    private let eyebrowLabel = NSTextField(labelWithString: "")
    private let partialBadge = InsightBadgeLabel(
        text: "Partial",
        textColor: InsightsTone.partialText,
        background: InsightsTone.partialBg
    )
    private let recordedMetric = InsightMetricView(caption: "Recorded", value: "0m")
    private let activeMetric = InsightMetricView(caption: "Active days", value: "0 / 0", showBar: true)
    private let playsMetric = InsightMetricView(caption: "Plays", value: "0")
    private let artistsMetric = InsightMetricView(caption: "Artists", value: "0")
    private let songsMetric = InsightMetricView(caption: "Songs", value: "0")
    private let gapNoteLabel = NSTextField(labelWithString: "")
    let sourceLabel = NSTextField(labelWithString: "")
    private let divider = NSView()
    private let sourceRow = NSView()
    private var compactMode = false
    private var stackTopConstraint: NSLayoutConstraint?
    private var stackBottomConstraint: NSLayoutConstraint?
    private let stack = NSStackView()
    private(set) var coverage: InsightCoverage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightsTone.surface
        borderColor = InsightsTone.cardBorder
        borderWidth = 0.5
        shadowOpacity = 0.03

        eyebrowLabel.attributedStringValue = NSAttributedString(string: "RECORDED COVERAGE · DAILY TRACKS", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightsTone.tertiary,
            .kern: 0.85
        ])

        periodLabel.font = InsightType.system(18, .semibold)
        periodLabel.textColor = InsightsTone.ink
        periodLabel.setContentHuggingPriority(.required, for: .horizontal)
        periodLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        partialBadge.translatesAutoresizingMaskIntoConstraints = false
        partialBadge.setContentHuggingPriority(.required, for: .horizontal)
        partialBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        rangeLabel.font = InsightType.system(12.5, .medium)
        rangeLabel.textColor = InsightsTone.secondary
        rangeLabel.alignment = .right
        rangeLabel.lineBreakMode = .byTruncatingTail
        rangeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rangeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        periodLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(periodLabel)
        topRow.addSubview(partialBadge)
        topRow.addSubview(rangeLabel)

        let metricsRow = NSStackView(views: [recordedMetric, activeMetric, playsMetric, artistsMetric, songsMetric])
        metricsRow.orientation = .horizontal
        metricsRow.distribution = .fillEqually
        metricsRow.alignment = .top
        metricsRow.spacing = 14
        metricsRow.translatesAutoresizingMaskIntoConstraints = false

        gapNoteLabel.font = InsightType.system(11.5, .medium)
        gapNoteLabel.textColor = InsightsTone.secondary
        gapNoteLabel.lineBreakMode = .byTruncatingTail
        gapNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        let sourceIcon = NSImageView(image: NSImage(systemSymbolName: "lock.doc", accessibilityDescription: nil) ?? NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)!)
        sourceIcon.contentTintColor = InsightsTone.tertiary
        sourceIcon.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
        sourceIcon.translatesAutoresizingMaskIntoConstraints = false

        sourceLabel.font = InsightType.system(11.5, .regular)
        sourceLabel.textColor = InsightsTone.tertiary
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        sourceRow.translatesAutoresizingMaskIntoConstraints = false
        sourceRow.addSubview(sourceIcon)
        sourceRow.addSubview(sourceLabel)

        let headGroup = NSStackView(views: [eyebrowLabel, topRow])
        headGroup.orientation = .vertical
        headGroup.alignment = .leading
        headGroup.spacing = 3
        headGroup.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(headGroup)
        stack.addArrangedSubview(metricsRow)
        stack.addArrangedSubview(gapNoteLabel)
        stack.addArrangedSubview(divider)
        stack.addArrangedSubview(sourceRow)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.setCustomSpacing(13, after: headGroup)
        stack.setCustomSpacing(9, after: metricsRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let topConstraint = stack.topAnchor.constraint(equalTo: topAnchor, constant: 15)
        let bottomConstraint = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        stackTopConstraint = topConstraint
        stackBottomConstraint = bottomConstraint

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            topConstraint,
            bottomConstraint,

            headGroup.widthAnchor.constraint(equalTo: stack.widthAnchor),
            topRow.widthAnchor.constraint(equalTo: headGroup.widthAnchor),
            metricsRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            gapNoteLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            sourceRow.widthAnchor.constraint(equalTo: stack.widthAnchor),

            periodLabel.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            periodLabel.topAnchor.constraint(equalTo: topRow.topAnchor),
            periodLabel.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),
            partialBadge.leadingAnchor.constraint(equalTo: periodLabel.trailingAnchor, constant: 9),
            partialBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            rangeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: partialBadge.trailingAnchor, constant: 12),
            rangeLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            rangeLabel.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),

            sourceIcon.leadingAnchor.constraint(equalTo: sourceRow.leadingAnchor),
            sourceIcon.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            sourceIcon.widthAnchor.constraint(equalToConstant: 14),
            sourceIcon.heightAnchor.constraint(equalToConstant: 14),
            sourceLabel.leadingAnchor.constraint(equalTo: sourceIcon.trailingAnchor, constant: 6),
            sourceLabel.trailingAnchor.constraint(equalTo: sourceRow.trailingAnchor),
            sourceLabel.topAnchor.constraint(equalTo: sourceRow.topAnchor),
            sourceLabel.bottomAnchor.constraint(equalTo: sourceRow.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setCompact(_ compact: Bool) {
        guard compactMode != compact else { return }
        compactMode = compact
        eyebrowLabel.isHidden = compact
        divider.isHidden = compact
        sourceRow.isHidden = compact
        stackTopConstraint?.constant = compact ? 11 : 15
        stackBottomConstraint?.constant = compact ? -10 : -14
        stack.spacing = compact ? 7 : 11
        if let headGroup = stack.arrangedSubviews.first {
            stack.setCustomSpacing(compact ? 8 : 13, after: headGroup)
        }
        if stack.arrangedSubviews.count > 1 {
            stack.setCustomSpacing(compact ? 6 : 9, after: stack.arrangedSubviews[1])
        }
        needsLayout = true
    }

    override func refreshAppearance() {
        super.refreshAppearance()
        divider.layer?.backgroundColor = resolvedCGColor(InsightsTone.hairline)
    }

    func update(period: ReplayPeriod, sourceSummary: String, sourceToolTip: String?) {
        let coverage = InsightCoverage(period: period)
        self.coverage = coverage
        periodLabel.stringValue = coverage.periodTitle
        rangeLabel.stringValue = coverage.rangeText
        rangeLabel.toolTip = sourceToolTip.map { "Recorded coverage · Daily Tracks\n\($0)" } ?? "Recorded coverage · Daily Tracks"
        partialBadge.isHidden = !coverage.isPartial
        partialBadge.toolTip = coverage.isPartial ? "Partial period: totals reflect recorded active days so far." : nil
        recordedMetric.update(caption: "Recorded", value: coverage.recordedText)
        activeMetric.update(caption: "Active days", value: coverage.activeDaysText, barFraction: coverage.activeFraction, isPartial: coverage.isPartial)
        playsMetric.update(caption: "Plays", value: coverage.playsText)
        artistsMetric.update(caption: "Artists", value: coverage.artistsText)
        songsMetric.update(caption: "Songs", value: coverage.songsText)
        gapNoteLabel.stringValue = coverage.coverageNote
        gapNoteLabel.textColor = coverage.activeFraction < 0.5 ? InsightsTone.partialText : InsightsTone.secondary
        sourceLabel.stringValue = sourceSummary
        sourceLabel.toolTip = sourceToolTip
        toolTip = sourceToolTip ?? sourceSummary
        let partialSpeech = coverage.isPartial ? " (partial)" : ""
        let sourceDetail = sourceToolTip ?? sourceSummary
        setAccessibilityLabel("Recorded coverage for \(coverage.periodTitle)\(partialSpeech): \(coverage.rangeText), \(coverage.recordedText) recorded, \(coverage.activeDaysText) active days, \(coverage.coverageNote), \(coverage.playsText) plays. Source: \(sourceDetail)")
    }
}

// MARK: - Insights view

final class InsightsView: NSView {
    let archive: ReplayArchive?
    let allInsights: [ListeningInsight]
    let sourcePath: String?
    var onOpenReplay: ((String) -> Void)?

    private(set) var periods: [ReplayPeriod] = []
    private(set) var selectedPeriodKey: String?
    private(set) var selectedKindFilter: String?
    private(set) var displayedInsights: [ListeningInsight] = []
    private(set) var cards: [InsightCardView] = []
    let missingStateView: InsightMissingStateView?

    let scrollView = NSScrollView()
    let document = FlippedView()
    let openReplayButton = InsightReplayButton(title: "Open Replay", symbolName: "play.fill", style: .primary)
    let previousButton = InsightIconButton(symbolName: "chevron.left", accessibilityLabel: "Older period", toolTip: "Older period (←)")
    let nextButton = InsightIconButton(symbolName: "chevron.right", accessibilityLabel: "Newer period", toolTip: "Newer period (→)")
    let periodButton = InsightPeriodPickerButton()
    let latestButton = InsightReplayButton(title: "Latest", style: .quiet)
    let coverageCard = InsightCoverageCard()
    let cardsStack = NSStackView()
    let emptyPeriodCard = InsightSurfaceView()
    let emptyPeriodTitle = NSTextField(labelWithString: "")
    let emptyPeriodDetail = NSTextField(wrappingLabelWithString: "")
    private let emptyOpenReplayButton = InsightReplayButton(title: "Open Replay", symbolName: "play.fill", style: .secondary)
    private let emptyJumpButton = InsightReplayButton(title: "", style: .quiet)
    private var emptyJumpTargetKey: String?

    let timelineScroll = InsightTimelineScrollView()
    let timelineBackButton = NSButton()
    let timelineForwardButton = NSButton()
    private let timelineStack = NSStackView()
    private var timelineChips: [InsightTimelineChip] = []
    private var timelineBackWidth: NSLayoutConstraint?
    private var timelineForwardWidth: NSLayoutConstraint?
    private var timelineBackGap: NSLayoutConstraint?
    private var timelineBoundsObserver: NSObjectProtocol?

    private var rankedByPeriod: [String: [ListeningInsight]] = [:]
    private var cachedCardsByPeriod: [String: [InsightCardView]] = [:]
    private var cachedCardPeriodOrder: [String] = []
    private let filterRow = InsightFilterRow()
    private let clearFilterButton = InsightReplayButton(title: "Clear filter", style: .quiet)

    private let titleLabel = NSTextField(labelWithString: "Listening insights")
    private let subtitleLabel = NSTextField(labelWithString: "Patterns, shifts and standouts inferred from your local Replay archive.")
    private let periodPositionLabel = NSTextField(labelWithString: "")
    private let sectionCountLabel = NSTextField(labelWithString: "")
    private let rankHintLabel = NSTextField(labelWithString: "Strongest signals first")
    private let contentStack = NSStackView()
    private let sectionGroup = NSStackView()
    private var isCompactLayout = false
    private var contentTopConstraint: NSLayoutConstraint?
    private var controlsTopConstraint: NSLayoutConstraint?
    private var dividerTopConstraint: NSLayoutConstraint?
    private var stripTopConstraint: NSLayoutConstraint?
    private var stripBottomConstraint: NSLayoutConstraint?

    init(archive: ReplayArchive?, insights: [ListeningInsight], sourcePath: String?) {
        self.archive = archive
        self.allInsights = insights
        self.sourcePath = sourcePath
        let orderedPeriods = (archive?.periods ?? []).sorted { $0.key < $1.key }
        let hasInsights = archive != nil && !insights.isEmpty

        if orderedPeriods.isEmpty || !hasInsights {
            let title: String
            let message: String
            if orderedPeriods.isEmpty {
                if HandoffContract.siblingExists("replay.json", beside: sourcePath) {
                    title = "Replay archive could not be read"
                    message = "replay.json beside dashboard.json could not be read as schema version 1. Rebuild it from the repository root:"
                } else {
                    title = "Insights need Replay data"
                    message = "Generate the Replay archive and ranked insights beside dashboard.json. Run this from the repository root:"
                }
            } else {
                if let archive,
                   HandoffContract.siblingExists("insights.json", beside: sourcePath),
                   !ReplayArchive.insightsFileIsReadable(beside: sourcePath, matchingThrough: archive.through) {
                    title = "Ranked insights unavailable"
                    message = "insights.json beside dashboard.json could not be read or has no matching entries. Rebuild the archive and insights from the repository root:"
                } else {
                    title = "No ranked insights yet"
                    message = "The Replay archive is ready, but insights.json has no matching entries. Rebuild the archive and insights from the repository root:"
                }
            }
            missingStateView = InsightMissingStateView(title: title, message: message, symbolName: "sparkles")
            super.init(frame: .zero)
            wantsLayer = true
            setLayerBackground(InsightsTone.canvas)
            setAccessibilityLabel("Insights unavailable")
            let missing = missingStateView!
            missing.translatesAutoresizingMaskIntoConstraints = false
            addSubview(missing)

            let privacyNote = NSTextField(labelWithString: "Private by default · stays offline on this Mac")
            privacyNote.font = InsightType.system(11.5, .medium)
            privacyNote.textColor = InsightsTone.tertiary
            privacyNote.translatesAutoresizingMaskIntoConstraints = false
            addSubview(privacyNote)

            NSLayoutConstraint.activate([
                missing.leadingAnchor.constraint(equalTo: leadingAnchor),
                missing.trailingAnchor.constraint(equalTo: trailingAnchor),
                missing.topAnchor.constraint(equalTo: topAnchor),
                missing.bottomAnchor.constraint(equalTo: bottomAnchor),
                privacyNote.centerXAnchor.constraint(equalTo: centerXAnchor),
                privacyNote.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24)
            ])
            clipsToBounds = true
            layer?.masksToBounds = true
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            return
        }

        missingStateView = nil
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        setLayerBackground(InsightsTone.canvas)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setAccessibilityLabel("Insights")
        periods = orderedPeriods
        selectedPeriodKey = orderedPeriods.last?.key
        for period in orderedPeriods {
            rankedByPeriod[period.key] = InsightPresentation.rankedInsights(allInsights, periodKey: period.key)
        }
        buildContent()
        if let key = selectedPeriodKey {
            applyPeriod(key: key, scrollToTop: false, animated: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        if layer != nil { setLayerBackground(InsightsTone.canvas) }
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }

    override func keyDown(with event: NSEvent) {
        let blocked: NSEvent.ModifierFlags = [.command, .option, .control]
        if event.modifierFlags.intersection(blocked).isEmpty, missingStateView == nil {
            switch event.keyCode {
            case 123: // Left arrow
                if stepPeriod(-1) { return }
            case 124: // Right arrow
                if stepPeriod(1) { return }
            case 33: // [
                if stepPeriod(-1) { return }
            case 30: // ]
                if stepPeriod(1) { return }
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    private func refocus() {
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    // MARK: Construction

    private func buildContent() {
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        // Header: editorial scale with a quiet privacy pill and single primary action.
        titleLabel.font = InsightType.system(30, .bold)
        titleLabel.textColor = InsightsTone.ink
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let privateBadge = InsightBadgeLabel(
            text: "Local · Private",
            textColor: InsightsTone.tertiary,
            background: InsightsTone.evidenceFill,
            font: InsightType.system(10.5, .medium),
            horizontalInset: 8, verticalInset: 3
        )
        privateBadge.toolTip = "All Replay and Insight files remain local on this Mac."

        let titleRow = NSStackView(views: [titleLabel, privateBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 10

        subtitleLabel.font = InsightType.system(13, .regular)
        subtitleLabel.textColor = InsightsTone.secondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [titleRow, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 5
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        openReplayButton.target = self
        openReplayButton.action = #selector(openCurrentReplay)
        openReplayButton.translatesAutoresizingMaskIntoConstraints = false
        openReplayButton.setContentHuggingPriority(.required, for: .horizontal)
        openReplayButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleStack)
        headerRow.addSubview(openReplayButton)
        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: openReplayButton.leadingAnchor, constant: -16),
            openReplayButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            openReplayButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor)
        ])

        // Period browser with stepper, menu picker, Latest shortcut, and compact timeline strip.
        let periodBar = InsightSurfaceView()
        periodBar.cornerRadius = 15
        periodBar.fillColor = InsightsTone.surface
        periodBar.borderColor = InsightsTone.cardBorder
        periodBar.borderWidth = 0.5
        periodBar.shadowOpacity = 0.025
        periodBar.translatesAutoresizingMaskIntoConstraints = false

        previousButton.target = self
        previousButton.action = #selector(showOlderPeriod)
        previousButton.translatesAutoresizingMaskIntoConstraints = false

        periodButton.translatesAutoresizingMaskIntoConstraints = false
        periodButton.onSelect = { [weak self] key in
            self?.selectPeriod(key: key)
            self?.refocus()
        }

        nextButton.target = self
        nextButton.action = #selector(showNewerPeriod)
        nextButton.translatesAutoresizingMaskIntoConstraints = false

        latestButton.target = self
        latestButton.action = #selector(jumpToLatest)
        latestButton.toolTip = "Return to the most recent period"
        latestButton.setAccessibilityLabel("Jump to latest period")
        latestButton.isHidden = true
        latestButton.translatesAutoresizingMaskIntoConstraints = false

        periodPositionLabel.font = InsightType.digits(11.5, .medium)
        periodPositionLabel.textColor = InsightsTone.tertiary
        periodPositionLabel.alignment = .right
        periodPositionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        periodPositionLabel.translatesAutoresizingMaskIntoConstraints = false

        let controlsRow = NSView()
        controlsRow.translatesAutoresizingMaskIntoConstraints = false
        controlsRow.addSubview(previousButton)
        controlsRow.addSubview(periodButton)
        controlsRow.addSubview(nextButton)
        controlsRow.addSubview(latestButton)
        controlsRow.addSubview(periodPositionLabel)

        let stripDivider = HairlineView(axis: .horizontal, color: InsightsTone.hairline)

        timelineScroll.hasHorizontalScroller = false
        timelineScroll.hasVerticalScroller = false
        timelineScroll.drawsBackground = false
        timelineScroll.borderType = .noBorder
        timelineScroll.horizontalScrollElasticity = .automatic
        timelineScroll.verticalScrollElasticity = .none
        timelineScroll.translatesAutoresizingMaskIntoConstraints = false
        timelineScroll.contentView.postsBoundsChangedNotifications = true
        timelineBoundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: timelineScroll.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.updateTimelineScrollAffordances() }
        }
        configureTimelineButton(
            timelineBackButton,
            symbol: "chevron.left",
            label: "Scroll periods earlier",
            toolTip: "Show earlier periods",
            action: #selector(scrollTimelineEarlier)
        )
        configureTimelineButton(
            timelineForwardButton,
            symbol: "chevron.right",
            label: "Scroll periods later",
            toolTip: "Show later periods",
            action: #selector(scrollTimelineLater)
        )

        timelineStack.orientation = .horizontal
        timelineStack.alignment = .centerY
        timelineStack.spacing = 4
        timelineStack.translatesAutoresizingMaskIntoConstraints = false
        let timelineDoc = FlippedView()
        timelineDoc.translatesAutoresizingMaskIntoConstraints = false
        timelineDoc.addSubview(timelineStack)
        timelineScroll.documentView = timelineDoc

        timelineChips = periods.map { period in
            let count = rankedByPeriod[period.key]?.count ?? 0
            let chip = InsightTimelineChip(period: period, signalCount: count)
            chip.target = self
            chip.action = #selector(selectTimelineChip(_:))
            timelineStack.addArrangedSubview(chip)
            return chip
        }

        let dotLegend = NSTextField(labelWithString: "Dot = insights · amber = in progress")
        dotLegend.font = InsightType.system(10.5, .regular)
        dotLegend.textColor = InsightsTone.tertiary
        dotLegend.setContentHuggingPriority(.required, for: .horizontal)
        dotLegend.setContentCompressionResistancePriority(.required, for: .horizontal)
        dotLegend.translatesAutoresizingMaskIntoConstraints = false

        let stripRow = NSView()
        stripRow.translatesAutoresizingMaskIntoConstraints = false
        stripRow.addSubview(timelineBackButton)
        stripRow.addSubview(timelineScroll)
        stripRow.addSubview(timelineForwardButton)
        stripRow.addSubview(dotLegend)

        periodBar.addSubview(controlsRow)
        periodBar.addSubview(stripDivider)
        periodBar.addSubview(stripRow)

        let controlsTop = controlsRow.topAnchor.constraint(equalTo: periodBar.topAnchor, constant: 10)
        let dividerTop = stripDivider.topAnchor.constraint(equalTo: controlsRow.bottomAnchor, constant: 8)
        let stripTop = stripRow.topAnchor.constraint(equalTo: stripDivider.bottomAnchor, constant: 6)
        let stripBottom = stripRow.bottomAnchor.constraint(equalTo: periodBar.bottomAnchor, constant: -7)
        controlsTopConstraint = controlsTop
        dividerTopConstraint = dividerTop
        stripTopConstraint = stripTop
        stripBottomConstraint = stripBottom

        NSLayoutConstraint.activate([
            controlsRow.leadingAnchor.constraint(equalTo: periodBar.leadingAnchor, constant: 12),
            controlsRow.trailingAnchor.constraint(equalTo: periodBar.trailingAnchor, constant: -14),
            controlsTop,
            controlsRow.heightAnchor.constraint(equalToConstant: 32),

            previousButton.leadingAnchor.constraint(equalTo: controlsRow.leadingAnchor),
            previousButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            periodButton.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 8),
            periodButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            nextButton.leadingAnchor.constraint(equalTo: periodButton.trailingAnchor, constant: 8),
            nextButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            latestButton.leadingAnchor.constraint(greaterThanOrEqualTo: nextButton.trailingAnchor, constant: 10),
            latestButton.trailingAnchor.constraint(equalTo: periodPositionLabel.leadingAnchor, constant: -10),
            latestButton.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),
            periodPositionLabel.trailingAnchor.constraint(equalTo: controlsRow.trailingAnchor),
            periodPositionLabel.centerYAnchor.constraint(equalTo: controlsRow.centerYAnchor),

            stripDivider.leadingAnchor.constraint(equalTo: periodBar.leadingAnchor, constant: 12),
            stripDivider.trailingAnchor.constraint(equalTo: periodBar.trailingAnchor, constant: -12),
            dividerTop,
            stripDivider.heightAnchor.constraint(equalToConstant: 1),

            stripRow.leadingAnchor.constraint(equalTo: periodBar.leadingAnchor, constant: 12),
            stripRow.trailingAnchor.constraint(equalTo: periodBar.trailingAnchor, constant: -14),
            stripTop,
            stripBottom,
            stripRow.heightAnchor.constraint(equalToConstant: 26),

            timelineBackButton.leadingAnchor.constraint(equalTo: stripRow.leadingAnchor),
            timelineBackButton.centerYAnchor.constraint(equalTo: stripRow.centerYAnchor),
            timelineBackButton.heightAnchor.constraint(equalToConstant: 24),
            timelineScroll.topAnchor.constraint(equalTo: stripRow.topAnchor),
            timelineScroll.bottomAnchor.constraint(equalTo: stripRow.bottomAnchor),
            timelineScroll.trailingAnchor.constraint(equalTo: timelineForwardButton.leadingAnchor, constant: -4),
            timelineForwardButton.centerYAnchor.constraint(equalTo: stripRow.centerYAnchor),
            timelineForwardButton.heightAnchor.constraint(equalToConstant: 24),
            timelineForwardButton.trailingAnchor.constraint(equalTo: dotLegend.leadingAnchor, constant: -8),
            dotLegend.trailingAnchor.constraint(equalTo: stripRow.trailingAnchor),
            dotLegend.centerYAnchor.constraint(equalTo: stripRow.centerYAnchor),

            timelineStack.leadingAnchor.constraint(equalTo: timelineDoc.leadingAnchor),
            timelineStack.trailingAnchor.constraint(equalTo: timelineDoc.trailingAnchor),
            timelineStack.topAnchor.constraint(equalTo: timelineDoc.topAnchor),
            timelineStack.bottomAnchor.constraint(equalTo: timelineDoc.bottomAnchor),
            timelineDoc.heightAnchor.constraint(equalTo: timelineScroll.contentView.heightAnchor)
        ])

        let backWidth = timelineBackButton.widthAnchor.constraint(equalToConstant: 0)
        let forwardWidth = timelineForwardButton.widthAnchor.constraint(equalToConstant: 0)
        let backGap = timelineScroll.leadingAnchor.constraint(equalTo: timelineBackButton.trailingAnchor, constant: 0)
        timelineBackWidth = backWidth
        timelineForwardWidth = forwardWidth
        timelineBackGap = backGap
        NSLayoutConstraint.activate([backWidth, forwardWidth, backGap])

        coverageCard.translatesAutoresizingMaskIntoConstraints = false

        // Section heading + reversible kind filter row.
        let sectionTitle = NSTextField(labelWithString: "Ranked insights")
        sectionTitle.font = InsightType.system(16, .semibold)
        sectionTitle.textColor = InsightsTone.ink

        sectionCountLabel.font = InsightType.system(12.5, .regular)
        sectionCountLabel.textColor = InsightsTone.secondary
        sectionCountLabel.lineBreakMode = .byTruncatingTail
        sectionCountLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        rankHintLabel.font = InsightType.system(11.5, .medium)
        rankHintLabel.textColor = InsightsTone.tertiary
        rankHintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let sectionRow = NSView()
        sectionRow.translatesAutoresizingMaskIntoConstraints = false
        let sectionLeft = NSStackView(views: [sectionTitle, sectionCountLabel])
        sectionLeft.orientation = .horizontal
        sectionLeft.alignment = .firstBaseline
        sectionLeft.spacing = 10
        sectionLeft.translatesAutoresizingMaskIntoConstraints = false
        rankHintLabel.translatesAutoresizingMaskIntoConstraints = false
        sectionRow.addSubview(sectionLeft)
        sectionRow.addSubview(rankHintLabel)
        NSLayoutConstraint.activate([
            sectionLeft.leadingAnchor.constraint(equalTo: sectionRow.leadingAnchor),
            sectionLeft.topAnchor.constraint(equalTo: sectionRow.topAnchor),
            sectionLeft.bottomAnchor.constraint(equalTo: sectionRow.bottomAnchor),
            sectionLeft.trailingAnchor.constraint(lessThanOrEqualTo: rankHintLabel.leadingAnchor, constant: -12),
            rankHintLabel.trailingAnchor.constraint(equalTo: sectionRow.trailingAnchor),
            rankHintLabel.centerYAnchor.constraint(equalTo: sectionRow.centerYAnchor)
        ])

        filterRow.translatesAutoresizingMaskIntoConstraints = false
        clearFilterButton.target = self
        clearFilterButton.action = #selector(clearFilter)
        clearFilterButton.isHidden = true

        sectionGroup.addArrangedSubview(sectionRow)
        sectionGroup.addArrangedSubview(filterRow)
        sectionGroup.orientation = .vertical
        sectionGroup.alignment = .leading
        sectionGroup.spacing = 9
        sectionGroup.translatesAutoresizingMaskIntoConstraints = false
        sectionRow.widthAnchor.constraint(equalTo: sectionGroup.widthAnchor).isActive = true
        filterRow.widthAnchor.constraint(equalTo: sectionGroup.widthAnchor).isActive = true

        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = 14
        cardsStack.translatesAutoresizingMaskIntoConstraints = false

        buildEmptyPeriodCard()

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 15
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let arranged: [NSView] = [headerRow, periodBar, coverageCard, sectionGroup, cardsStack, emptyPeriodCard]
        for view in arranged {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)

        let contentTop = contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 18)
        contentTopConstraint = contentTop

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentTop,
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 960)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func buildEmptyPeriodCard() {
        emptyPeriodCard.cornerRadius = StatePresentation.cardRadius
        emptyPeriodCard.fillColor = StatePresentation.surface
        emptyPeriodCard.borderColor = StatePresentation.border
        emptyPeriodCard.borderWidth = StatePresentation.cardBorderWidth
        emptyPeriodCard.shadowOpacity = StatePresentation.cardShadowOpacity
        emptyPeriodCard.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.isHidden = true

        let iconWell = NSView()
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = StatePresentation.iconWellRadius
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(StatePresentation.accentSoft)
        iconWell.translatesAutoresizingMaskIntoConstraints = false
        let icon = StateSymbolView(image: NSImage(systemSymbolName: "chart.line.uptrend.xyaxis", accessibilityDescription: nil)!)
        icon.contentTintColor = StatePresentation.accent
        icon.symbolConfiguration = .init(pointSize: StatePresentation.iconPointSize, weight: .semibold)
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        emptyPeriodTitle.font = InsightType.system(17, .semibold)
        emptyPeriodTitle.textColor = StatePresentation.ink
        emptyPeriodTitle.lineBreakMode = .byWordWrapping
        emptyPeriodTitle.maximumNumberOfLines = 0

        emptyPeriodDetail.font = InsightType.system(13, .regular)
        emptyPeriodDetail.textColor = StatePresentation.secondary
        emptyPeriodDetail.maximumNumberOfLines = 0
        emptyPeriodDetail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyOpenReplayButton.target = self
        emptyOpenReplayButton.action = #selector(openCurrentReplay)
        emptyJumpButton.target = self
        emptyJumpButton.action = #selector(performEmptyJump)

        let actions = NSStackView(views: [emptyOpenReplayButton, emptyJumpButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10

        let textStack = NSStackView(views: [emptyPeriodTitle, emptyPeriodDetail, actions])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 6
        textStack.setCustomSpacing(12, after: emptyPeriodDetail)

        let row = NSStackView(views: [iconWell, textStack])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        emptyPeriodCard.addSubview(row)
        NSLayoutConstraint.activate([
            iconWell.widthAnchor.constraint(equalToConstant: 36),
            iconWell.heightAnchor.constraint(equalToConstant: 36),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: emptyPeriodCard.leadingAnchor, constant: 22),
            row.trailingAnchor.constraint(equalTo: emptyPeriodCard.trailingAnchor, constant: -22),
            row.topAnchor.constraint(equalTo: emptyPeriodCard.topAnchor, constant: 20),
            row.bottomAnchor.constraint(equalTo: emptyPeriodCard.bottomAnchor, constant: -20),
            emptyPeriodTitle.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),
            emptyPeriodDetail.widthAnchor.constraint(equalTo: textStack.widthAnchor)
        ])
    }

    private func updateCompactLayout() {
        guard missingStateView == nil, bounds.width > 0, bounds.height > 0 else { return }
        let compact = bounds.width <= 760 || bounds.height <= 700
        guard compact != isCompactLayout else { return }
        isCompactLayout = compact
        titleLabel.font = InsightType.system(compact ? 24 : 30, .bold)
        titleLabel.toolTip = compact ? subtitleLabel.stringValue : nil
        subtitleLabel.isHidden = compact
        rankHintLabel.isHidden = compact
        contentTopConstraint?.constant = compact ? 12 : 18
        contentStack.spacing = compact ? 10 : 15
        sectionGroup.spacing = compact ? 6 : 9
        controlsTopConstraint?.constant = compact ? 7 : 10
        dividerTopConstraint?.constant = compact ? 5 : 8
        stripTopConstraint?.constant = compact ? 4 : 6
        stripBottomConstraint?.constant = compact ? -5 : -7
        coverageCard.setCompact(compact)
    }

    override func layout() {
        updateCompactLayout()
        super.layout()
        updateTimelineScrollAffordances()
    }

    private func configureTimelineButton(
        _ button: NSButton,
        symbol: String,
        label: String,
        toolTip: String,
        action: Selector
    ) {
        button.isBordered = false
        button.bezelStyle = .inline
        button.setButtonType(.momentaryChange)
        button.focusRingType = .default
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        button.contentTintColor = InsightsTone.secondary
        button.toolTip = toolTip
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func updateTimelineScrollAffordances() {
        guard timelineScroll.documentView != nil else { return }
        let docWidth = timelineScroll.documentView?.frame.width ?? 0
        let viewport = timelineScroll.contentView.bounds.width
        let overflow = docWidth > viewport + 1 && viewport > 1
        let x = timelineScroll.contentView.bounds.origin.x
        let maxX = max(0, docWidth - viewport)
        let canBack = overflow && x > 1
        let canForward = overflow && x < maxX - 1
        timelineBackButton.isHidden = !overflow
        timelineForwardButton.isHidden = !overflow
        timelineBackWidth?.constant = overflow ? 22 : 0
        timelineForwardWidth?.constant = overflow ? 22 : 0
        timelineBackGap?.constant = overflow ? 4 : 0
        timelineBackButton.isEnabled = canBack
        timelineForwardButton.isEnabled = canForward
        timelineBackButton.contentTintColor = canBack ? InsightsTone.secondary : InsightsTone.tertiary
        timelineForwardButton.contentTintColor = canForward ? InsightsTone.secondary : InsightsTone.tertiary
    }

    @objc private func scrollTimelineEarlier() {
        scrollTimeline(by: -1)
    }

    @objc private func scrollTimelineLater() {
        scrollTimeline(by: 1)
    }

    private func scrollTimeline(by direction: CGFloat) {
        guard let document = timelineScroll.documentView else { return }
        let clip = timelineScroll.contentView
        let maxX = max(0, document.frame.width - clip.bounds.width)
        let step = max(120, clip.bounds.width * 0.6)
        let target = min(max(0, clip.bounds.origin.x + direction * step), maxX)
        clip.scroll(to: NSPoint(x: target, y: clip.bounds.origin.y))
        timelineScroll.reflectScrolledClipView(clip)
        updateTimelineScrollAffordances()
    }

    // MARK: Period & filter state

    var periodKeys: [String] { periods.map(\.key) }

    var timelineChipViews: [NSView] { timelineChips }

    func timelineChipView(for key: String) -> NSView? {
        timelineChips.first { $0.periodKey == key }
    }

    func selectPeriod(key: String) {
        guard periods.contains(where: { $0.key == key }) else { return }
        applyPeriod(key: key, scrollToTop: true, animated: true)
    }

    func setKindFilter(_ kind: String?) {
        let normalized = kind?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (normalized?.isEmpty == true) ? nil : normalized
        guard target != selectedKindFilter else {
            selectedKindFilter = nil
            renderCurrentPeriodInsights(animated: true)
            return
        }
        selectedKindFilter = target
        renderCurrentPeriodInsights(animated: true)
    }

    /// Negative step moves to an older period; positive moves newer.
    @discardableResult
    func stepPeriod(_ delta: Int) -> Bool {
        guard let key = selectedPeriodKey, let index = periods.firstIndex(where: { $0.key == key }) else { return false }
        let target = index + delta
        guard periods.indices.contains(target) else { return false }
        applyPeriod(key: periods[target].key, scrollToTop: true, animated: true)
        return true
    }

    private func applyPeriod(key: String, scrollToTop: Bool, animated: Bool) {
        guard let index = periods.firstIndex(where: { $0.key == key }) else { return }
        let period = periods[index]
        selectedPeriodKey = key
        let title = InsightPresentation.periodTitle(for: key)
        periodButton.setTitle(title)
        periodButton.menuItems = periods.reversed().map { item in
            let count = rankedByPeriod[item.key]?.count ?? 0
            let suffix = count == 0 ? "no insights" : "\(count) \(count == 1 ? "insight" : "insights")"
            let kindTag = InsightPresentation.isYearKey(item.key) ? " · Year" : ""
            let partialTag = item.partial ? " · Partial" : ""
            return InsightPeriodPickerButton.InsightPeriodMenuItem(
                key: item.key,
                title: "\(InsightPresentation.periodTitle(for: item.key))\(kindTag)\(partialTag) · \(suffix)",
                selected: item.key == key
            )
        }
        previousButton.isEnabled = index > 0
        nextButton.isEnabled = index < periods.count - 1
        latestButton.isHidden = index == periods.count - 1
        periodPositionLabel.stringValue = "Period \(index + 1) of \(periods.count)"

        for chip in timelineChips {
            chip.isCurrent = chip.periodKey == key
        }
        if let activeChip = timelineChips.first(where: { $0.periodKey == key }) {
            timelineScroll.selectedChip = activeChip
            timelineScroll.layoutSubtreeIfNeeded()
            timelineScroll.revealSelection()
        }
        updateTimelineScrollAffordances()

        let through = archive?.through ?? ""
        let throughText = InsightPresentation.formattedDate(through)
        let countLabel = "\(allInsights.count) \(allInsights.count == 1 ? "insight" : "insights")"
        let sourceSummary = "Through \(throughText) · \(countLabel)"
        let provenance = InsightPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: through,
            insightCount: allInsights.count
        )
        let tooltip = sourcePath.map {
            "\(provenance)\n\($0)\nreplay.json (recorded totals) + insights.json (derived signals)"
        } ?? provenance
        coverageCard.update(period: period, sourceSummary: sourceSummary, sourceToolTip: tooltip)

        // Reset filter only if switching periods leaves the active filter with zero results across this period.
        let ranked = rankedByPeriod[key] ?? []
        if let activeFilter = selectedKindFilter,
           InsightPresentation.filterInsights(ranked, kind: activeFilter).isEmpty {
            selectedKindFilter = nil
        }

        openReplayButton.setAccessibilityLabel("Open Replay for \(title)")
        openReplayButton.toolTip = "Open Replay at \(title)"
        emptyOpenReplayButton.title = "Open \(title) Replay"
        emptyOpenReplayButton.setAccessibilityLabel("Open Replay for \(title)")
        emptyOpenReplayButton.invalidateIntrinsicContentSize()

        renderCurrentPeriodInsights(animated: animated)

        if scrollToTop {
            document.scroll(.zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func renderCurrentPeriodInsights(animated: Bool) {
        guard let key = selectedPeriodKey else { return }
        let title = InsightPresentation.periodTitle(for: key)
        let ranked = rankedByPeriod[key] ?? []
        let kinds = InsightPresentation.availableKinds(in: ranked)

        // Capture the currently displayed hero fractions before the card set
        // changes so a period or filter switch can spring from what was visible.
        var previousComparisonFractions: [String: InsightComparisonFractions] = [:]
        if animated && !InsightMetalRuntime.reduceMotion {
            for card in cards where previousComparisonFractions[card.insight.kind] == nil {
                if let fractions = card.visibleComparisonFractions {
                    previousComparisonFractions[card.insight.kind] = fractions
                }
            }
        }

        rebuildFilterBar(kinds: kinds, totalCount: ranked.count)

        displayedInsights = InsightPresentation.filterInsights(ranked, kind: selectedKindFilter)
        for view in cardsStack.arrangedSubviews {
            cardsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let periodIsPartial = periods.first(where: { $0.key == key })?.partial ?? false
        if selectedKindFilter == nil, let cached = cachedCardsByPeriod[key], cached.count == displayedInsights.count {
            cards = cached
        } else {
            let built = displayedInsights.enumerated().map { index, insight -> InsightCardView in
                let card = InsightCardView(insight: insight, rank: index + 1, periodIsPartial: periodIsPartial)
                card.onOpenReplay = { [weak self] item in
                    self?.onOpenReplay?(item.period)
                }
                return card
            }
            if selectedKindFilter == nil {
                cachedCardsByPeriod[key] = built
                cachedCardPeriodOrder.removeAll { $0 == key }
                cachedCardPeriodOrder.append(key)
                while cachedCardPeriodOrder.count > 4 {
                    let evicted = cachedCardPeriodOrder.removeFirst()
                    cachedCardsByPeriod.removeValue(forKey: evicted)
                }
            }
            cards = built
        }
        for card in cards {
            cardsStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
        }
        if !previousComparisonFractions.isEmpty {
            for card in cards {
                if let from = previousComparisonFractions[card.insight.kind] {
                    card.applyComparisonMorph(from: from, animated: animated)
                }
            }
        }

        let count = displayedInsights.count
        sectionCountLabel.stringValue = InsightPresentation.sectionCountText(
            displayed: count,
            total: ranked.count,
            filterName: selectedKindFilter.map(InsightPresentation.kindLabel),
            title: title
        )

        cardsStack.isHidden = count == 0
        emptyPeriodCard.isHidden = count > 0

        if let filter = selectedKindFilter, ranked.count > 0 {
            emptyPeriodTitle.stringValue = "No \(InsightPresentation.kindLabel(filter)) insights for \(title)"
            emptyPeriodDetail.stringValue = "Clear the active filter to view all \(ranked.count) ranked insights for this period."
            emptyJumpTargetKey = nil
            emptyJumpButton.title = "Show all signals"
            emptyJumpButton.isHidden = false
        } else {
            emptyPeriodTitle.stringValue = "No ranked insights for \(title)"
            emptyPeriodDetail.stringValue = "Browse another period or open Replay for this period to explore its recorded listening history."
            if let nearest = InsightPresentation.nearestPeriodWithInsights(from: key, in: periods, insights: allInsights) {
                emptyJumpTargetKey = nearest.key
                emptyJumpButton.title = "Jump to \(InsightPresentation.periodTitle(for: nearest.key)) →"
                emptyJumpButton.isHidden = false
                emptyJumpButton.invalidateIntrinsicContentSize()
            } else {
                emptyJumpTargetKey = nil
                emptyJumpButton.isHidden = true
            }
        }

        guard animated, !Motion.systemReduceMotion else {
            Motion.settle(cardsStack)
            Motion.settle(emptyPeriodCard)
            return
        }
        Motion.pulse(cardsStack, from: 0.72, duration: Motion.quick, curve: .enter)
        Motion.pulse(emptyPeriodCard, from: 0.72, duration: Motion.quick, curve: .enter)
    }

    private func rebuildFilterBar(kinds: [String], totalCount: Int) {
        filterRow.subviews.forEach { $0.removeFromSuperview() }
        filterRow.needsLayout = true
        guard kinds.count > 1, totalCount > 1 else {
            filterRow.isHidden = true
            return
        }
        filterRow.isHidden = false
        let allPill = InsightFilterPill(title: "All (\(totalCount))", filterKey: nil)
        allPill.isSelectedPill = selectedKindFilter == nil
        allPill.target = self
        allPill.action = #selector(selectFilterPill(_:))
        filterRow.addSubview(allPill)

        for kind in kinds {
            let pill = InsightFilterPill(title: InsightPresentation.kindLabel(kind), filterKey: kind)
            pill.isSelectedPill = selectedKindFilter == kind
            pill.target = self
            pill.action = #selector(selectFilterPill(_:))
            filterRow.addSubview(pill)
        }
        if selectedKindFilter != nil {
            clearFilterButton.isHidden = false
            filterRow.addSubview(clearFilterButton)
        } else {
            clearFilterButton.isHidden = true
        }
    }

    /// Restores the newest-period default state used when the section is entered.
    func resetForReentry() {
        guard let latest = periods.last?.key else { return }
        if selectedPeriodKey == latest && selectedKindFilter == nil { return }
        selectedKindFilter = nil
        applyPeriod(key: latest, scrollToTop: false, animated: false)
    }

    // MARK: Actions

    @objc private func showOlderPeriod() {
        _ = stepPeriod(-1)
        refocus()
    }

    @objc private func showNewerPeriod() {
        _ = stepPeriod(1)
        refocus()
    }

    @objc private func jumpToLatest() {
        guard let latest = periods.last?.key else { return }
        selectPeriod(key: latest)
        refocus()
    }

    @objc private func selectTimelineChip(_ sender: InsightTimelineChip) {
        selectPeriod(key: sender.periodKey)
        refocus()
    }

    @objc private func selectFilterPill(_ sender: InsightFilterPill) {
        setKindFilter(sender.filterKey)
        refocus()
    }

    @objc private func clearFilter() {
        setKindFilter(nil)
        refocus()
    }

    @objc private func performEmptyJump() {
        if let target = emptyJumpTargetKey {
            selectPeriod(key: target)
        } else {
            setKindFilter(nil)
        }
        refocus()
    }

    @objc private func openCurrentReplay() {
        guard let key = selectedPeriodKey else { return }
        onOpenReplay?(key)
    }
}
