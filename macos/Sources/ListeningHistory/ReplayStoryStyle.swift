import AppKit
import QuartzCore

// MARK: - Palette

enum ReplayPalette {
    static let ink = NSColor(hex: 0x0A0817)
    static let inkSoft = NSColor(hex: 0x14102B)
    static let ice = NSColor(hex: 0xF4F1FF)
    static let lavender = NSColor(hex: 0xB8B0D9)
    static let muted = NSColor(hex: 0x9B94BC) // improved contrast on deep ink backdrop
    static let violet = NSColor(hex: 0x6945E5)
    static let violetBright = NSColor(hex: 0x8F73FF)
    static let apricot = NSColor(hex: 0xFFB27A)
    static let coral = NSColor(hex: 0xFF6F61)
    static let mint = NSColor(hex: 0x8FE3C0)
    static let lilac = NSColor(hex: 0xBCA9FF)
    static let peach = NSColor(hex: 0xFFD3AE)
    static let rose = NSColor(hex: 0xFF9C8C)

    static let artPalette: [NSColor] = [violet, apricot, coral, lilac, peach, rose, violetBright, mint]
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

    static func rounded(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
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

    init(_ text: String, font: NSFont, color: NSColor = ReplayPalette.ice, maxLines: Int = 0,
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

// MARK: - Glass panel

class ReplayPanelView: FlippedView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        drawGlass()
        drawPanelContent()
    }

    func drawPanelContent() {}

    func drawGlass() {
        ReplayGlass.draw(in: bounds, flipped: true)
    }
}

enum ReplayGlass {
    static func draw(in bounds: NSRect, flipped: Bool) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius: CGFloat = min(26, bounds.width * 0.07)
        let path = ReplayDraw.rounded(rect, radius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = CGSize(width: 0, height: -10)
        shadow.set()
        NSColor(hex: 0x1B1438).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let gradient = NSGradient(colors: [
            NSColor.white.withAlphaComponent(0.095),
            NSColor.white.withAlphaComponent(0.032)
        ])
        gradient?.draw(in: path, angle: -90)
        // Soft violet sheen along the top edge.
        let sheen = NSGradient(colors: [
            ReplayPalette.violet.withAlphaComponent(0.16),
            ReplayPalette.violet.withAlphaComponent(0.0)
        ])
        let sheenY = flipped ? 0 : bounds.height
        sheen?.draw(fromCenter: NSPoint(x: bounds.width * 0.18, y: sheenY),
                    radius: 0,
                    toCenter: NSPoint(x: bounds.width * 0.18, y: sheenY),
                    radius: max(bounds.width, bounds.height) * 0.72,
                    options: [])
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.085).setStroke()
        path.lineWidth = 0.75
        path.stroke()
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
        let valueFont = ReplayType.digits(valueSize, .bold)
        let valueY: CGFloat = 0
        let valueAttrs = ReplayDraw.attributed(valueText, font: valueFont, color: ReplayPalette.ice,
                                               lineBreak: .byTruncatingTail, tracking: -0.6)
        let valueHeight = ceil(valueFont.ascender - valueFont.descender + valueFont.leading)
        ReplayDraw.draw(valueAttrs, in: NSRect(x: 0, y: valueY, width: bounds.width, height: valueHeight + 4))
        let captionFont = ReplayType.font(captionSize, .medium)
        let captionTop = valueY + valueHeight + 2
        let captionHeight = max(0, bounds.height - captionTop)
        guard captionHeight > 4 else { return }
        let caption = ReplayDraw.attributed(metric.caption, font: captionFont, color: ReplayPalette.lavender,
                                            lineSpacing: 2, lineBreak: .byTruncatingTail)
        ReplayDraw.draw(caption, in: NSRect(x: 0, y: captionTop, width: bounds.width, height: captionHeight + 2), truncates: true)
    }

    static func measuredHeight(metric: ReplayMetric, width: CGFloat, valueSize: CGFloat, captionSize: CGFloat = 13.5) -> CGFloat {
        let valueFont = ReplayType.digits(valueSize, .bold)
        let valueHeight = ceil(valueFont.ascender - valueFont.descender + valueFont.leading)
        let captionFont = ReplayType.font(captionSize, .medium)
        let captionHeight = ReplayTextView.measuredHeight(metric.caption, font: captionFont, width: width, maxLines: 2, lineSpacing: 2)
        return valueHeight + 2 + captionHeight + 4
    }
}

// MARK: - Backdrop

final class ReplayBackdropView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        ctx.saveGState()
        ctx.clip(to: rect)
        defer { ctx.restoreGState() }
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        NSColor(hex: 0x0A0817).setFill()
        bounds.fill()

        // Base diagonal ink wash.
        if let base = CGGradient(colorsSpace: colorSpace, colors: [
            NSColor(hex: 0x171030).cgColor,
            NSColor(hex: 0x0C091D).cgColor,
            NSColor(hex: 0x070511).cgColor
        ] as CFArray, locations: [0, 0.52, 1]) {
            ctx.saveGState()
            ctx.drawLinearGradient(base, start: CGPoint(x: rect.minX, y: rect.minY),
                                   end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
            ctx.restoreGState()
        }

        drawGlow(ctx, colorSpace: colorSpace, center: CGPoint(x: rect.width * 0.86, y: rect.height * 0.06),
                 radius: max(rect.width * 0.62, rect.height * 1.02), color: ReplayPalette.violet, alpha: 0.46)
        drawGlow(ctx, colorSpace: colorSpace, center: CGPoint(x: rect.width * 0.02, y: rect.height * 0.98),
                 radius: rect.width * 0.58, color: ReplayPalette.coral, alpha: 0.15)
        drawGlow(ctx, colorSpace: colorSpace, center: CGPoint(x: rect.width * 0.72, y: rect.height * 1.04),
                 radius: rect.width * 0.44, color: ReplayPalette.apricot, alpha: 0.10)

        // Quiet vignette to focus the deck.
        if let vignette = CGGradient(colorsSpace: colorSpace, colors: [
            NSColor.clear.cgColor,
            NSColor(hex: 0x05030D, alpha: 0.42).cgColor
        ] as CFArray, locations: [0.62, 1]) {
            ctx.saveGState()
            ctx.drawRadialGradient(vignette, startCenter: CGPoint(x: rect.midX, y: rect.midY), startRadius: 0,
                                   endCenter: CGPoint(x: rect.midX, y: rect.midY),
                                   endRadius: hypot(rect.width, rect.height) * 0.62, options: [])
            ctx.restoreGState()
        }
    }

    private func drawGlow(_ ctx: CGContext, colorSpace: CGColorSpace, center: CGPoint, radius: CGFloat,
                          color: NSColor, alpha: CGFloat) {
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: [
            color.withAlphaComponent(alpha).cgColor,
            color.withAlphaComponent(alpha * 0.35).cgColor,
            color.withAlphaComponent(0).cgColor
        ] as CFArray, locations: [0, 0.45, 1]) else { return }
        ctx.saveGState()
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        ctx.restoreGState()
    }
}

// MARK: - Period chips

final class ReplayChipButton: NSButton {
    enum Style { case year, month }

    let periodKey: String
    let style: Style
    var selected = false { didSet { needsDisplay = true } }
    var activeYear = false { didSet { needsDisplay = true } }
    var chipTitle: String
    var chipFont: NSFont?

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

    override func drawFocusRingMask() {
        ReplayDraw.rounded(bounds.insetBy(dx: 0.5, dy: 0.5), radius: bounds.height / 2).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = cell?.isHighlighted ?? false
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = rect.height / 2
        let path = ReplayDraw.rounded(rect, radius: radius)
        var fill: NSColor
        var stroke: NSColor
        var textColor: NSColor
        if selected {
            if style == .month {
                fill = ReplayPalette.apricot
                stroke = ReplayPalette.peach.withAlphaComponent(0.9)
                textColor = NSColor(hex: 0x1B102E)
            } else {
                fill = ReplayPalette.violet
                stroke = ReplayPalette.violetBright.withAlphaComponent(0.85)
                textColor = .white
            }
        } else if activeYear {
            fill = ReplayPalette.violet.withAlphaComponent(0.24)
            stroke = ReplayPalette.violetBright.withAlphaComponent(0.8)
            textColor = ReplayPalette.ice
        } else {
            fill = NSColor.white.withAlphaComponent(pressed ? 0.16 : 0.055)
            stroke = NSColor.white.withAlphaComponent(pressed ? 0.28 : 0.11)
            textColor = ReplayPalette.lavender
        }
        if pressed && !selected {
            fill = NSColor.white.withAlphaComponent(0.17)
        }
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = 1
        path.stroke()

        let font = chipFont ?? ReplayType.font(bounds.width < 38 ? 10.5 : 11.5, selected ? .bold : .semibold)
        ReplayDraw.drawLine(chipTitle, font: font, color: textColor, in: rect,
                            alignment: .center, lineBreak: .byTruncatingTail, tracking: 0.15)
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
            let circle = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(ovalIn: circle)
            let fill = NSColor.white.withAlphaComponent(pressed ? 0.16 : (hovering && enabled ? 0.11 : 0.065))
            fill.setFill()
            path.fill()
            NSColor.white.withAlphaComponent(enabled ? (hovering ? 0.30 : 0.16) : 0.07).setStroke()
            path.lineWidth = 1
            path.stroke()
            drawGlyph(in: rect, color: enabled ? ReplayPalette.ice : ReplayPalette.muted.withAlphaComponent(0.5), pressed: pressed)
            return
        }

        let font = ReplayType.font(13.5, .semibold)
        let textColor: NSColor
        if look == .filled {
            let path = ReplayDraw.rounded(rect.insetBy(dx: 0.5, dy: 0.5), radius: rect.height / 2)
            let base = enabled ? ReplayPalette.violet : NSColor.white.withAlphaComponent(0.07)
            base.setFill()
            path.fill()
            if enabled {
                NSGradient(colors: [
                    (pressed ? ReplayPalette.violet : (hovering ? ReplayPalette.violetBright : ReplayPalette.violet)),
                    (pressed ? ReplayPalette.violet.mixed(with: .black, fraction: 0.18) : ReplayPalette.violet)
                ])?.draw(in: path, angle: -90)
                NSColor.white.withAlphaComponent(hovering ? 0.36 : 0.22).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
            textColor = enabled ? .white : ReplayPalette.muted.withAlphaComponent(0.65)
        } else {
            if pressed || hovering {
                let fill = NSColor.white.withAlphaComponent(pressed ? 0.11 : (hovering ? 0.07 : 0))
                fill.setFill()
                ReplayDraw.rounded(rect.insetBy(dx: 0.5, dy: 0.5), radius: rect.height / 2).fill()
            }
            textColor = enabled ? ReplayPalette.lavender : ReplayPalette.muted.withAlphaComponent(0.5)
        }

        let glyphSize: CGFloat = 13
        let labelAttrs = NSAttributedString(string: label, attributes: [
            .font: font, .foregroundColor: textColor, .paragraphStyle: paragraph
        ])
        let labelWidth = ceil(labelAttrs.size().width)
        let gap: CGFloat = 7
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
        let scale: CGFloat = size * (glyph == .restart ? 0.42 : 0.26)
        let path = NSBezierPath()
        path.lineWidth = glyph == .restart ? 1.7 : 2.0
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
            let r = scale
            path.appendArc(withCenter: origin, radius: r, startAngle: 55, endAngle: 330, clockwise: false)
            // Arrow head at the open end (55 degrees).
            let angle = CGFloat(55) * .pi / 180
            let tip = CGPoint(x: origin.x + r * cos(angle), y: origin.y + r * sin(angle))
            path.move(to: CGPoint(x: tip.x - r * 0.42, y: tip.y - r * 0.05))
            path.line(to: tip)
            path.line(to: CGPoint(x: tip.x - r * 0.12, y: tip.y - r * 0.44))
        }
        color.setStroke()
        path.stroke()
    }
}

// MARK: - Chapter progress

final class ReplayProgressView: FlippedView {
    var count = 0 { didSet { needsDisplay = true; updateAccessibility() } }
    var current = 0 { didSet { needsDisplay = true; updateAccessibility() } }
    var chapterNames: [String] = [] { didSet { updateAccessibility() } }
    var onSelect: ((Int) -> Void)?

    private var hoveredIndex: Int?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = segmentRects().firstIndex { $0.insetBy(dx: -3, dy: -6).contains(point) }
        if hit != hoveredIndex {
            hoveredIndex = hit
            if let hit, chapterNames.indices.contains(hit) {
                toolTip = "Chapter \(hit + 1) · \(chapterNames[hit])"
            } else if let hit {
                toolTip = "Chapter \(hit + 1) of \(count)"
            } else {
                toolTip = "Click any segment to jump to a chapter"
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
        let gap: CGFloat = count > 12 ? 4 : 6
        let totalGap = gap * CGFloat(count - 1)
        let width = max(2, (bounds.width - totalGap) / CGFloat(count))
        let height: CGFloat = 5
        let y = (bounds.height - height) / 2
        return (0..<count).map { index in
            NSRect(x: CGFloat(index) * (width + gap), y: y, width: width, height: height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (index, rect) in segmentRects().enumerated() {
            let drawRect = index == hoveredIndex ? rect.insetBy(dx: 0, dy: -1) : rect
            let path = ReplayDraw.rounded(drawRect, radius: drawRect.height / 2)
            let color: NSColor
            if index < current {
                color = ReplayPalette.violetBright.withAlphaComponent(index == hoveredIndex ? 1.0 : 0.92)
            } else if index == current {
                color = ReplayPalette.apricot
            } else {
                color = NSColor.white.withAlphaComponent(index == hoveredIndex ? 0.30 : 0.14)
            }
            color.setFill()
            path.fill()
            if index == current {
                let glow = ReplayDraw.rounded(drawRect.insetBy(dx: -1, dy: -1), radius: drawRect.height / 2 + 1)
                ReplayPalette.apricot.withAlphaComponent(0.24).setFill()
                glow.fill()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let rects = segmentRects()
        if let index = rects.firstIndex(where: { $0.insetBy(dx: -3, dy: -6).contains(point) }) {
            onSelect?(index)
        }
    }
}
