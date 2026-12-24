import AppKit
import QuartzCore

// MARK: - Palette

/// Listening almanac tokens: warm paper, graphite ink, hairline rules and a
/// single iris accent. No gradients, glows or glass.
enum ReplayPalette {
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }
    }

    // Paper surfaces
    static let paper = dynamic(light: 0xFCFCFA, dark: 0x141419)
    static let plate = dynamic(light: 0xF7F5EF, dark: 0x1C1C23)

    // Ink
    static let ink = dynamic(light: 0x16161B, dark: 0xF1F0EA)
    static let secondary = dynamic(light: 0x5A5864, dark: 0xB6B3BF)
    static let tertiary = dynamic(light: 0x7A7885, dark: 0x8F8C9A)

    // Rules
    static let rule = dynamic(light: 0xE2DFD6, dark: 0x34333D)
    static let ruleSoft = dynamic(light: 0xECEAE3, dark: 0x2A2932)

    // Iris accent: bright marks/text on dark paper, deeper fills for solid blocks.
    static let iris = dynamic(light: 0x5B3FD9, dark: 0xA391FF)
    static let irisDeep = dynamic(light: 0x4A2FC0, dark: 0xBEB0FF)
    static let irisTint = dynamic(light: 0xEFEBFF, dark: 0x2C2648)
    static let irisSoft = dynamic(light: 0x8F7EF2, dark: 0x7E6BE8)
    static let irisBorder = dynamic(light: 0xD1C7FC, dark: 0x463C7A)
    static let irisFill = dynamic(light: 0x5B3FD9, dark: 0x6A55E8)
    static let irisFillHover = dynamic(light: 0x4A2FC0, dark: 0x7C69F5)
    static let irisFillPressed = dynamic(light: 0x3D28A8, dark: 0x8D7BFA)
    static let onIris = NSColor.white
    static let onStrongFill = dynamic(light: 0xFFFFFF, dark: 0x15151A)
    static let disabledFill = dynamic(light: 0xE7E4DC, dark: 0x2C2B34)
    static let disabledInk = dynamic(light: 0x7A7885, dark: 0x807D8C)
    static let emptyCell = dynamic(light: 0xEEEBE3, dark: 0x26262E)

    /// Heat-scale ramp for the calendar, built from iris tints on paper and
    /// brightened for dark paper so every step stays legible.
    static let heatRamp: [NSColor] = [
        dynamic(light: 0xE4DEFB, dark: 0x2B2548),
        dynamic(light: 0xC3B6F7, dark: 0x3E3470),
        dynamic(light: 0x9784EE, dark: 0x5848A8),
        dynamic(light: 0x6E54E2, dark: 0x7A63E0),
        dynamic(light: 0x4A2FC0, dark: 0xA38FFF)
    ]

    /// Genre colors follow the app's editorial palette, lightened on dark paper.
    static func genreColor(for name: String) -> NSColor {
        NSColor(name: nil) { appearance in
            let base = Theme.genreColor(for: name)
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? base.mixed(with: .white, fraction: 0.34) : base
        }
    }
}

enum ReplayType {
    static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func digits(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    /// Shrinks display type until the wrapped string fits the line budget, so long
    /// artist, track, album and insight titles stay legible and never clip.
    static func fitted(_ text: String, maxWidth: CGFloat, maxLines: Int, maximum: CGFloat, minimum: CGFloat,
                       weight: NSFont.Weight, lineHeightRatio: CGFloat = 1.08, tracking: CGFloat = 0) -> NSFont {
        guard maxWidth > 1, maxLines > 0 else { return font(maximum, weight) }
        let trimmed = text.isEmpty ? " " : text
        let step: CGFloat = 1.5
        let style = ReplayDraw.paragraph(lineBreak: .byWordWrapping)
        var size = maximum
        while size > minimum {
            let candidate = font(size, weight)
            var attributes: [NSAttributedString.Key: Any] = [.font: candidate, .paragraphStyle: style]
            if tracking != 0 { attributes[.kern] = tracking }
            let attr = NSAttributedString(string: trimmed, attributes: attributes)
            let natural = ceil(candidate.ascender - candidate.descender + candidate.leading)
            let limit = natural * CGFloat(maxLines) + 2
            let rect = attr.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            if rect.height <= limit { return candidate }
            size -= step
        }
        return font(minimum, weight)
    }
}

enum ReplayDraw {
    static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    static func paragraph(lineSpacing: CGFloat = 0, alignment: NSTextAlignment = .left,
                          lineBreak: NSLineBreakMode = .byWordWrapping, lineHeight: CGFloat? = nil) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = lineBreak
        style.lineSpacing = lineSpacing
        if let lineHeight {
            style.minimumLineHeight = lineHeight
            style.maximumLineHeight = lineHeight
        }
        return style
    }

    static func attributed(_ text: String, font: NSFont, color: NSColor,
                           lineSpacing: CGFloat = 0, alignment: NSTextAlignment = .left,
                           lineBreak: NSLineBreakMode = .byWordWrapping, lineHeight: CGFloat? = nil,
                           tracking: CGFloat = 0) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph(lineSpacing: lineSpacing, alignment: alignment, lineBreak: lineBreak, lineHeight: lineHeight)
        ]
        if tracking != 0 { attributes[.kern] = tracking }
        return NSAttributedString(string: text, attributes: attributes)
    }

    static func textSize(_ text: String, font: NSFont, maxWidth: CGFloat, lineSpacing: CGFloat = 0,
                         lineHeight: CGFloat? = nil, tracking: CGFloat = 0) -> CGSize {
        let attr = attributed(text, font: font, color: .black, lineSpacing: lineSpacing, lineHeight: lineHeight, tracking: tracking)
        let rect = attr.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    static func draw(_ attr: NSAttributedString, in rect: NSRect, truncates: Bool = false) {
        let options: NSString.DrawingOptions = truncates
            ? [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]
            : [.usesLineFragmentOrigin, .usesFontLeading]
        attr.draw(with: rect, options: options)
    }

    static func drawLine(_ text: String, font: NSFont, color: NSColor, in rect: NSRect,
                         alignment: NSTextAlignment = .left, lineBreak: NSLineBreakMode = .byTruncatingTail,
                         tracking: CGFloat = 0, baselineY: CGFloat? = nil) {
        let attr = attributed(text, font: font, color: color, alignment: alignment, lineBreak: lineBreak, tracking: tracking)
        let height = ceil(font.ascender - font.descender + font.leading)
        let y = baselineY.map { $0 - font.ascender } ?? rect.minY + (rect.height - height) / 2
        draw(attr, in: NSRect(x: rect.minX, y: y, width: rect.width, height: height + 2))
    }

    static func rule(in rect: NSRect, color: NSColor = ReplayPalette.rule, thickness: CGFloat = 1) {
        color.setFill()
        let aligned = rect.width < rect.height
            ? CGRect(x: rect.midX - thickness / 2, y: rect.minY, width: thickness, height: rect.height)
            : CGRect(x: rect.minX, y: rect.midY - thickness / 2, width: rect.width, height: thickness)
        aligned.fill()
    }
}

extension NSColor {
    func mixed(with other: NSColor, fraction: CGFloat) -> NSColor {
        let t = min(1, max(0, fraction))
        let a = usingColorSpace(.sRGB) ?? self
        let b = other.usingColorSpace(.sRGB) ?? other
        return NSColor(
            srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
            green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
            blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t,
            alpha: a.alphaComponent + (b.alphaComponent - a.alphaComponent) * t
        )
    }
}

// MARK: - Wrapped text view

final class ReplayTextView: FlippedView {
    var text: String {
        didSet {
            setAccessibilityLabel(text)
            setAccessibilityValue(text)
            toolTip = text
            needsLayout = true
            superview?.needsLayout = true
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var font: NSFont
    let color: NSColor
    let lineSpacing: CGFloat
    let tracking: CGFloat
    var fixedLineHeight: CGFloat?
    var maxLines: Int
    let alignment: NSTextAlignment
    let truncates: Bool
    let truncatingSingleLine: Bool

    init(_ text: String, font: NSFont, color: NSColor = ReplayPalette.ink, maxLines: Int = 0,
         lineSpacing: CGFloat = 0, fixedLineHeight: CGFloat? = nil, tracking: CGFloat = 0,
         alignment: NSTextAlignment = .left, truncatingSingleLine: Bool = true) {
        self.text = text
        self.font = font
        self.color = color
        self.lineSpacing = lineSpacing
        self.tracking = tracking
        self.fixedLineHeight = fixedLineHeight
        self.maxLines = maxLines
        self.alignment = alignment
        self.truncatingSingleLine = truncatingSingleLine
        self.truncates = maxLines > 0 && (maxLines > 1 || truncatingSingleLine)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        setAccessibilityValue(text)
        toolTip = text
    }

    required init?(coder: NSCoder) { fatalError() }

    private var lineBreak: NSLineBreakMode {
        maxLines == 1 && truncatingSingleLine ? .byTruncatingTail : .byWordWrapping
    }

    private var attributedText: NSAttributedString {
        ReplayDraw.attributed(text, font: font, color: color, lineSpacing: lineSpacing,
                              alignment: alignment, lineBreak: lineBreak, lineHeight: fixedLineHeight,
                              tracking: tracking)
    }

    static func measuredHeight(_ text: String, font: NSFont, width: CGFloat, maxLines: Int = 0,
                               lineSpacing: CGFloat = 0, fixedLineHeight: CGFloat? = nil,
                               tracking: CGFloat = 0, truncatingSingleLine: Bool = true) -> CGFloat {
        guard width > 1 else { return 0 }
        let style = ReplayDraw.paragraph(lineSpacing: lineSpacing,
                                         lineBreak: maxLines == 1 && truncatingSingleLine ? .byTruncatingTail : .byWordWrapping,
                                         lineHeight: fixedLineHeight)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style]
        if tracking != 0 { attrs[.kern] = tracking }
        let attr = NSAttributedString(string: text.isEmpty ? " " : text, attributes: attrs)
        let rect = attr.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading])
        var height = ceil(rect.height)
        let unit = fixedLineHeight ?? ReplayDraw.lineHeight(font)
        if maxLines > 0 {
            let cap = ceil(unit * CGFloat(maxLines) + lineSpacing * CGFloat(max(0, maxLines - 1)))
            height = min(height, cap)
        }
        return max(ceil(unit * 0.92), height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1 else { return }
        ReplayDraw.draw(attributedText, in: NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height + 2),
                        truncates: truncates)
    }
}

// MARK: - Data plate

/// The right-hand column of every chapter is one flat paper plate: a warm
/// tint bounded by a top and bottom rule, with no radius, shadow or card kit.
class ReplayPanelView: FlippedView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        drawPlate()
        drawPanelContent()
    }

    func drawPanelContent() {}

    func drawPlate() {
        ReplayPlate.draw(in: bounds)
    }
}

enum ReplayPlate {
    static let padX: CGFloat = 24
    static let padTop: CGFloat = 20
    static let padBottom: CGFloat = 18

    static func draw(in bounds: NSRect) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        ReplayPalette.plate.setFill()
        bounds.fill()
        ReplayDraw.rule(in: CGRect(x: 0, y: 0, width: bounds.width, height: 1), color: ReplayPalette.rule)
        ReplayDraw.rule(in: CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1), color: ReplayPalette.rule)
    }

    /// Draws the standard plate heading and returns the y where content may start.
    @discardableResult
    static func drawHeading(_ title: String, detail: String = "", in bounds: NSRect, y: CGFloat = 20) -> CGFloat {
        let titleFont = ReplayType.font(14, .semibold)
        let titleH = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
        ReplayDraw.drawLine(title, font: titleFont, color: ReplayPalette.ink,
                            in: CGRect(x: padX, y: y, width: bounds.width - padX * 2, height: titleH + 2))
        if !detail.isEmpty {
            let detailFont = ReplayType.font(12, .regular)
            let detailH = ceil(detailFont.ascender - detailFont.descender + detailFont.leading)
            let detailW = ceil(ReplayDraw.textSize(detail, font: detailFont, maxWidth: bounds.width).width) + 2
            ReplayDraw.drawLine(detail, font: detailFont, color: ReplayPalette.secondary,
                                in: CGRect(x: bounds.width - padX - detailW, y: y + 2, width: detailW, height: detailH + 2),
                                alignment: .right)
        }
        return y + titleH + 14
    }
}

// MARK: - Hero metric

final class ReplayMetricView: FlippedView {
    let metric: ReplayMetric
    var valueSize: CGFloat
    let captionSize: CGFloat
    private(set) var progress: Double = 1

    init(metric: ReplayMetric, valueSize: CGFloat, captionSize: CGFloat = 13.5) {
        self.metric = metric
        self.valueSize = valueSize
        self.captionSize = captionSize
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    var valueText: String { ReplayMetricFormat.text(for: metric, progress: progress) }

    func setProgress(_ value: Double) {
        let clamped = min(1, max(0, value))
        guard abs(clamped - progress) > 0.0005 || (clamped == 1 && progress != 1) else { return }
        progress = clamped
        updateAccessibility()
        needsDisplay = true
    }

    private func updateAccessibility() {
        setAccessibilityLabel("\(ReplayMetricFormat.finalText(for: metric)), \(metric.caption)")
        setAccessibilityValue(ReplayMetricFormat.finalText(for: metric))
    }

    override func draw(_ dirtyRect: NSRect) {
        let valueFont = ReplayType.digits(valueSize, .semibold)
        let valueAttrs = ReplayDraw.attributed(valueText, font: valueFont, color: ReplayPalette.ink,
                                               lineBreak: .byTruncatingTail, tracking: -1.0)
        let valueHeight = ceil(valueFont.ascender - valueFont.descender + valueFont.leading)
        ReplayDraw.draw(valueAttrs, in: NSRect(x: -1, y: 0, width: bounds.width + 2, height: valueHeight + 4))
        let captionFont = ReplayType.font(captionSize, .regular)
        let captionTop = valueHeight + 1
        let captionHeight = max(0, bounds.height - captionTop)
        guard captionHeight > 4 else { return }
        let caption = ReplayDraw.attributed(metric.caption, font: captionFont, color: ReplayPalette.secondary,
                                            lineSpacing: 2, lineBreak: .byTruncatingTail)
        ReplayDraw.draw(caption, in: NSRect(x: 0, y: captionTop, width: bounds.width, height: captionHeight + 2), truncates: true)
    }

    static func measuredHeight(metric: ReplayMetric, width: CGFloat, valueSize: CGFloat, captionSize: CGFloat = 13.5) -> CGFloat {
        let valueFont = ReplayType.digits(valueSize, .semibold)
        let valueHeight = ceil(valueFont.ascender - valueFont.descender + valueFont.leading)
        let captionFont = ReplayType.font(captionSize, .regular)
        let captionHeight = ReplayTextView.measuredHeight(metric.caption, font: captionFont, width: width, maxLines: 2, lineSpacing: 2)
        return valueHeight + 1 + captionHeight + 3
    }
}

// MARK: - Backdrop

/// Opaque paper canvas. Covers any host layer colour behind Replay.
final class ReplayBackdropView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        ReplayPalette.paper.setFill()
        bounds.fill()
    }
}

// MARK: - Period ledger cells

/// A cell in the header's period ledger. Year cells are plain text tabs with an
/// iris underline; month cells are hairline grid cells that fill iris when selected.
final class ReplayChipButton: NSButton {
    enum Style { case year, month }

    let periodKey: String
    let style: Style
    var selected = false { didSet { needsDisplay = true } }
    var activeYear = false { didSet { needsDisplay = true } }
    var chipTitle: String
    var chipFont: NSFont?
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    init(title: String, key: String, style: Style) {
        self.chipTitle = title
        self.periodKey = key
        self.style = style
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        focusRingType = .default
        self.title = ""
        setAccessibilityLabel("\(style == .year ? "Year" : "Month") \(title)")
        toolTip = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func drawFocusRingMask() {
        let radius: CGFloat = style == .year ? 3 : 2
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted ?? false
        let font = chipFont ?? ReplayType.font(style == .year ? 13 : 11.5, selected ? .semibold : .medium)
        if style == .year {
            let textColor: NSColor = selected ? ReplayPalette.ink : (activeYear ? ReplayPalette.iris : ReplayPalette.secondary)
            if hovering || pressed {
                ReplayPalette.irisTint.withAlphaComponent(pressed ? 0.9 : 0.55).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 3), xRadius: 3, yRadius: 3).fill()
            }
            ReplayDraw.drawLine(chipTitle, font: ReplayType.digits(font.pointSize, selected ? .semibold : .medium),
                                color: textColor, in: bounds, alignment: .center, lineBreak: .byClipping)
            if selected {
                let markY = bounds.maxY - 2.5
                ReplayDraw.rule(in: CGRect(x: 8, y: markY, width: bounds.width - 16, height: 2), color: ReplayPalette.iris, thickness: 2)
            }
            return
        }

        let rect = bounds
        if selected {
            ReplayPalette.irisFill.setFill()
            rect.fill()
        } else if hovering || pressed {
            ReplayPalette.irisTint.withAlphaComponent(pressed ? 0.95 : 0.6).setFill()
            rect.fill()
        } else {
            ReplayPalette.paper.setFill()
            rect.fill()
        }
        // Ledger grid: top and bottom rules plus a vertical divider on the left.
        ReplayPalette.rule.setFill()
        CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1).fill()
        CGRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1).fill()
        if !selected {
            ReplayPalette.ruleSoft.setFill()
            CGRect(x: rect.minX, y: rect.minY, width: 1, height: rect.height).fill()
        }
        let textColor: NSColor = selected ? ReplayPalette.onIris : (hovering ? ReplayPalette.irisDeep : ReplayPalette.secondary)
        ReplayDraw.drawLine(chipTitle, font: ReplayType.digits(font.pointSize, selected ? .semibold : .medium),
                            color: textColor, in: rect, alignment: .center, lineBreak: .byTruncatingTail)
    }
}

// MARK: - Footer action buttons

final class ReplayActionButton: NSButton {
    enum Glyph { case chevronLeft, chevronRight, restart }
    enum Look { case circle, filled, plain }

    let glyph: Glyph
    let look: Look
    let label: String
    private var hovering = false
    private var trackingArea: NSTrackingArea?

    init(glyph: Glyph, look: Look, label: String) {
        self.glyph = glyph
        self.look = look
        self.label = label
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        focusRingType = .none
        title = ""
        setAccessibilityLabel(label)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted ?? false
        let enabled = isEnabled
        let rect = bounds
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping

        if look == .circle {
            let box = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
            let fill: NSColor
            if !enabled { fill = ReplayPalette.paper }
            else if pressed { fill = ReplayPalette.irisTint }
            else if hovering { fill = ReplayPalette.irisTint.withAlphaComponent(0.55) }
            else { fill = ReplayPalette.paper }
            fill.setFill()
            path.fill()
            ReplayPalette.rule.setStroke()
            path.lineWidth = 1
            path.stroke()
            drawGlyph(in: rect, color: enabled ? ReplayPalette.ink : ReplayPalette.disabledInk.withAlphaComponent(0.55), pressed: pressed)
            return
        }

        let font = ReplayType.font(13, .semibold)
        let textColor: NSColor
        if look == .filled {
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            let base: NSColor
            if !enabled { base = ReplayPalette.disabledFill }
            else if pressed { base = ReplayPalette.irisFillPressed }
            else if hovering { base = ReplayPalette.irisFillHover }
            else { base = ReplayPalette.irisFill }
            base.setFill()
            path.fill()
            textColor = enabled ? ReplayPalette.onIris : ReplayPalette.disabledInk
        } else {
            if enabled && (pressed || hovering) {
                ReplayPalette.irisTint.withAlphaComponent(pressed ? 0.9 : 0.55).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: 3), xRadius: 3, yRadius: 3).fill()
            }
            textColor = enabled ? ReplayPalette.secondary : ReplayPalette.disabledInk.withAlphaComponent(0.55)
        }

        let glyphSize: CGFloat = 12
        let labelAttrs = NSAttributedString(string: label, attributes: [
            .font: font, .foregroundColor: textColor, .paragraphStyle: paragraph
        ])
        let labelWidth = ceil(labelAttrs.size().width)
        let gap: CGFloat = 6
        let total = glyphSize + gap + labelWidth
        let startX = rect.midX - total / 2
        let glyphRect = NSRect(x: startX, y: rect.midY - glyphSize / 2, width: glyphSize, height: glyphSize)
        drawGlyph(in: glyphRect, color: textColor, pressed: pressed)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        labelAttrs.draw(in: NSRect(x: startX + glyphSize + gap, y: rect.midY - lineHeight / 2, width: labelWidth + 2, height: lineHeight + 2))
    }

    private func drawGlyph(in rect: NSRect, color: NSColor, pressed: Bool) {
        let size: CGFloat = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX, y: rect.midY)
        let scale: CGFloat = size * (glyph == .restart ? 0.36 : 0.24)
        let path = NSBezierPath()
        path.lineWidth = glyph == .restart ? 1.5 : 1.7
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch glyph {
        case .chevronLeft:
            let dx: CGFloat = pressed ? -1 : 0
            let half: CGFloat = scale * 0.45
            path.move(to: CGPoint(x: origin.x + half + dx, y: origin.y - scale))
            path.line(to: CGPoint(x: origin.x - half + dx, y: origin.y))
            path.line(to: CGPoint(x: origin.x + half + dx, y: origin.y + scale))
        case .chevronRight:
            let dx: CGFloat = pressed ? 1 : 0
            let half: CGFloat = scale * 0.45
            path.move(to: CGPoint(x: origin.x - half + dx, y: origin.y - scale))
            path.line(to: CGPoint(x: origin.x + half + dx, y: origin.y))
            path.line(to: CGPoint(x: origin.x - half + dx, y: origin.y + scale))
        case .restart:
            let r = scale * 1.05
            // Open circle with an arrowhead at the upper-right gap.
            path.appendArc(withCenter: origin, radius: r, startAngle: -40, endAngle: 250, clockwise: false)
            let angle = CGFloat(-40) * .pi / 180
            let tip = CGPoint(x: origin.x + r * cos(angle), y: origin.y + r * sin(angle))
            path.move(to: CGPoint(x: tip.x - r * 0.62, y: tip.y + r * 0.12))
            path.line(to: tip)
            path.line(to: CGPoint(x: tip.x - r * 0.10, y: tip.y + r * 0.66))
        }
        color.setStroke()
        path.stroke()
    }
}

// MARK: - Chapter progress

/// Ledger tick strip: a hairline track with one tick per chapter; visited
/// ticks are iris, the current tick is a taller iris mark.
final class ReplayProgressView: FlippedView {
    var count = 0 { didSet { needsDisplay = true; updateAccessibility() } }
    var current = 0 {
        didSet {
            if moveTimer == nil { displayPosition = nil }
            needsDisplay = true
            updateAccessibility()
        }
    }
    var chapterNames: [String] = [] { didSet { updateAccessibility() } }
    var onSelect: ((Int) -> Void)?

    private var hoveredIndex: Int?
    private var trackingArea: NSTrackingArea?
    /// Fractional index of the current chapter marker while it eases to a new
    /// chapter; nil means it rests exactly on `current`.
    private var displayPosition: CGFloat?
    private var moveTimer: Timer?
    private var moveStart: CFTimeInterval = 0
    private var moveFrom: CGFloat = 0
    private var moveTo: CGFloat = 0
    private let moveDuration: CFTimeInterval = 0.22

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { settle() }
    }

    /// Sets the chapter and eases the marker there when motion is allowed.
    func setCurrent(_ index: Int, animated: Bool) {
        let target = CGFloat(index)
        guard animated, window?.isVisible == true, count > 1,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            settle()
            if current != index { current = index } else { displayPosition = nil; needsDisplay = true }
            return
        }
        let start = displayPosition ?? CGFloat(current)
        if current != index { current = index }
        guard abs(start - target) > 0.001 else {
            settle()
            return
        }
        moveTimer?.invalidate()
        moveFrom = start
        moveTo = target
        displayPosition = start
        moveStart = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepMove() }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        moveTimer = timer
        needsDisplay = true
    }

    /// Ends any in-flight marker movement immediately at the current chapter.
    func settle() {
        moveTimer?.invalidate()
        moveTimer = nil
        displayPosition = nil
        needsDisplay = true
    }

    private func stepMove() {
        let raw = min(1, max(0, (CACurrentMediaTime() - moveStart) / moveDuration))
        let eased = 1 - pow(1 - raw, 3)
        displayPosition = moveFrom + (moveTo - moveFrom) * CGFloat(eased)
        needsDisplay = true
        if raw >= 1 {
            moveTimer?.invalidate()
            moveTimer = nil
            displayPosition = nil
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = segmentRects().firstIndex { $0.insetBy(dx: -3, dy: -8).contains(point) }
        if hit != hoveredIndex {
            hoveredIndex = hit
            if let hit, chapterNames.indices.contains(hit) {
                toolTip = "Chapter \(hit + 1), \(chapterNames[hit])"
            } else if let hit {
                toolTip = "Chapter \(hit + 1) of \(count)"
            } else {
                toolTip = "Select a chapter"
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateAccessibility() {
        let safe = count > 0 ? min(max(current, 0), count - 1) : 0
        let name = chapterNames.indices.contains(safe) ? ", \(chapterNames[safe])" : ""
        setAccessibilityLabel("Story progress")
        setAccessibilityValue(count > 0 ? "Chapter \(safe + 1) of \(count)\(name)" : "No chapters")
    }

    private func segmentRects() -> [NSRect] {
        guard count > 0, bounds.width > 0 else { return [] }
        let gap: CGFloat = count > 12 ? 4 : 5
        let totalGap = gap * CGFloat(count - 1)
        let width = max(2, (bounds.width - totalGap) / CGFloat(count))
        let height: CGFloat = 6
        let y = (bounds.height - height) / 2
        return (0..<count).map { index in
            NSRect(x: CGFloat(index) * (width + gap), y: y, width: width, height: height)
        }
    }

    private func markerX(in rects: [NSRect], position: CGFloat) -> CGFloat {
        guard !rects.isEmpty else { return 0 }
        let clamped = min(max(position, 0), CGFloat(rects.count - 1))
        let lower = Int(floor(clamped))
        let upper = min(rects.count - 1, lower + 1)
        let frac = clamped - CGFloat(lower)
        return rects[lower].midX + (rects[upper].midX - rects[lower].midX) * frac
    }

    override func draw(_ dirtyRect: NSRect) {
        let rects = segmentRects()
        guard let first = rects.first, let last = rects.last else { return }
        // Hairline rail behind the ticks.
        ReplayDraw.rule(in: CGRect(x: first.minX, y: bounds.midY - 0.5, width: last.maxX - first.minX, height: 1),
                        color: ReplayPalette.ruleSoft)
        let position = displayPosition ?? CGFloat(current)
        for (index, rect) in rects.enumerated() {
            guard index != current else { continue }
            let hovered = index == hoveredIndex
            let tickW: CGFloat = hovered ? 4 : 3
            let tickH: CGFloat = rect.height + (hovered ? 2 : 0)
            let color: NSColor
            if index < current {
                color = ReplayPalette.irisSoft
            } else {
                color = hovered ? ReplayPalette.irisSoft : ReplayPalette.rule
            }
            let tick = CGRect(x: rect.midX - tickW / 2, y: rect.midY - tickH / 2, width: tickW, height: tickH)
            color.setFill()
            NSBezierPath(roundedRect: tick, xRadius: 1, yRadius: 1).fill()
        }
        if count > 0, current >= 0, current < count {
            let x = markerX(in: rects, position: position)
            let moving = displayPosition != nil
            let hovered = hoveredIndex == current
            let tickW: CGFloat = moving ? 4 : (hovered ? 4 : 3)
            let tickH: CGFloat = moving ? 12 : (hovered ? 12 : 10)
            let tick = CGRect(x: x - tickW / 2, y: bounds.midY - tickH / 2, width: tickW, height: tickH)
            ReplayPalette.iris.setFill()
            NSBezierPath(roundedRect: tick, xRadius: 1, yRadius: 1).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let rects = segmentRects()
        if let index = rects.firstIndex(where: { $0.insetBy(dx: -3, dy: -8).contains(point) }) {
            onSelect?(index)
        }
    }
}
