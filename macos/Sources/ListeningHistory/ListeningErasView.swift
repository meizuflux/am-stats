import AppKit

// MARK: - Local accessible tokens (>= 4.5:1 contrast on #FFFFFF, #FCFCFA, #F3F2EE)

private enum EraTone {
    static let secondaryInk = NSColor.adaptive(light: 0x4E4D57, dark: 0xC0BEC9)
    static let mutedInk = NSColor.adaptive(light: 0x5D5C66, dark: 0xA9A7B4)
    static var hairline: NSColor { InsightPalette.border.withAlphaComponent(0.75) }
    static let hairlineSoft = InsightPalette.borderSubtle
    static let meterTrack = NSColor.adaptive(light: 0xECEAE6, dark: 0x30303A)
    static let meterStrong = NSColor.adaptive(light: 0xC6C3CE, dark: 0x55555F)
    static let tileFill = NSColor.adaptive(light: 0xF7F6F2, dark: 0x22222A)
    static var rowHover: NSColor { InsightPalette.surfaceHover }

    // Semantic confidence tones (all text >= 4.5:1 on fill)
    static let highText = InsightPalette.violetDeep
    static let highFill = InsightPalette.violetSoft
    static let highBorder = InsightPalette.violetBorder
    static let highStripe = InsightPalette.violet

    static let mediumText = NSColor.adaptive(light: 0x4E4D57, dark: 0xC0BEC9)
    static let mediumFill = NSColor.adaptive(light: 0xF2F1EC, dark: 0x28282F)
    static let mediumBorder = NSColor.adaptive(light: 0xDCD9D0, dark: 0x3C3C46)
    static let mediumStripe = NSColor.adaptive(light: 0x7E7C88, dark: 0xA6A4B2)

    static let lowText = NSColor.adaptive(light: 0x8A4B12, dark: 0xF0B25E)
    static let lowFill = NSColor.adaptive(light: 0xFFF2E6, dark: 0x3A2B18)
    static let lowBorder = NSColor.adaptive(light: 0xF0D1B0, dark: 0x5A4326)
    static let lowStripe = NSColor.adaptive(light: 0xC67A30, dark: 0xE0A24A)

    static let unknownText = NSColor.adaptive(light: 0x5D5C66, dark: 0xA9A7B4)
    static let unknownFill = NSColor.adaptive(light: 0xF3F2EE, dark: 0x24242B)
    static let unknownBorder = NSColor.adaptive(light: 0xE2E0D8, dark: 0x383842)
    static let unknownBar = NSColor.adaptive(light: 0x8E8C96, dark: 0xA5A3AF)

    // Semantic driver tones (all text >= 4.5:1 on fill and white)
    static let risingText = NSColor.adaptive(light: 0x1E6B45, dark: 0x7BD69F)
    static let risingFill = NSColor.adaptive(light: 0xEAF5EE, dark: 0x1C3226)
    static let risingBorder = NSColor.adaptive(light: 0xC7E5D3, dark: 0x2F5A40)
    static let risingBar = NSColor.adaptive(light: 0x2E8B57, dark: 0x4EBE7C)

    static let fallingText = NSColor.adaptive(light: 0x9E3B33, dark: 0xFF9A8F)
    static let fallingFill = NSColor.adaptive(light: 0xFCEEEB, dark: 0x3A2220)
    static let fallingBorder = NSColor.adaptive(light: 0xF0CCC6, dark: 0x5E3632)
    static let fallingBar = NSColor.adaptive(light: 0xC45A4F, dark: 0xE5766B)

    static let genreBar = NSColor.adaptive(light: 0x3E60B8, dark: 0x6C8FE8)
    static let tealBar = NSColor.adaptive(light: 0x2D7E79, dark: 0x4FB3AE)
    static let hatchStroke = NSColor.adaptive(light: 0xB4B2BE, dark: 0x6A6877, alpha: 0.55)
    static let gapFill = NSColor.adaptive(light: 0xF4F3EF, dark: 0x24242B)

    static func confidenceStyle(for confidence: String?) -> (text: NSColor, fill: NSColor, border: NSColor, stripe: NSColor) {
        switch confidence?.lowercased() {
        case "high":
            return (highText, highFill, highBorder, highStripe)
        case "medium":
            return (mediumText, mediumFill, mediumBorder, mediumStripe)
        case "low":
            return (lowText, lowFill, lowBorder, lowStripe)
        default:
            return (unknownText, unknownFill, unknownBorder, mediumStripe)
        }
    }
}

// MARK: - Formatting from reported fields only

enum ListeningErasPresentation {
    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSize = 3
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()

    static func groupedInteger(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", value * 100)
    }

    static func decimal(_ value: Double, places: Int = 2) -> String {
        String(format: "%.\(places)f", value)
    }

    static func signedPoints(_ value: Double) -> String {
        String(format: "%+.2f pp", value)
    }

    static func intervalRange(_ interval: ListeningErasReport.DisplayInterval) -> String {
        if interval.isPercent {
            return "\(percent(interval.low))–\(percent(interval.high))"
        }
        return "\(decimal(interval.low, places: interval.places))–\(decimal(interval.high, places: interval.places))"
    }

    static func summary(for era: ListeningErasReport.Era) -> String {
        var parts: [String] = []
        if let weeks = era.supportedWeeks { parts.append("\(weeks) supported weeks") }
        if let duration = era.durationMs {
            parts.append("\(FormatSupport.formatDuration(milliseconds: duration)) recorded")
        }
        if let plays = era.plays { parts.append("\(plays) plays") }
        return parts.isEmpty ? "Summary not reported in this file." : parts.joined(separator: " · ")
    }

    static func attribution(for era: ListeningErasReport.Era) -> String {
        var parts: [String] = []
        if let artist = era.topArtist {
            parts.append("Top known artist: \(artist.name) (\(percent(artist.fraction)) of exposure)")
        }
        if let genre = era.topGenre {
            parts.append("Top known genre: \(genre.name) (\(percent(genre.fraction)) of exposure)")
        }
        if let unknown = era.unknownArtistShare {
            parts.append("Unknown artist share: \(percent(unknown))")
        }
        if let unknown = era.unknownGenreShare {
            parts.append("Unknown genre share: \(percent(unknown))")
        }
        if let effective = era.effectiveArtists {
            parts.append("Effective known artists: \(decimal(effective, places: 1))")
        }
        if let hhi = era.artistHHI {
            parts.append("Artist HHI (known): \(decimal(hhi, places: 3))")
        }
        return parts.isEmpty
            ? "Attribution and concentration details are not included in this report."
            : parts.joined(separator: "\n")
    }

    static func uncertainty(for era: ListeningErasReport.Era) -> String {
        var lines: [String] = []
        if !era.confidenceReasons.isEmpty {
            lines.append("Confidence basis: " + era.confidenceReasons.joined(separator: " · "))
        }
        let intervals = ListeningErasReport.orderedIntervals(for: era).map {
            "\($0.label) \(intervalRange($0))"
        }
        if !intervals.isEmpty {
            lines.append("95% week-block bootstrap intervals: " + intervals.joined(separator: "; "))
        }
        if lines.isEmpty {
            lines.append("No confidence basis or bootstrap intervals reported in this file.")
        }
        return lines.joined(separator: "\n")
    }

    static func boundary(for era: ListeningErasReport.Era) -> String {
        if !era.isDetailed {
            return "Boundary evidence requires the full eras.json report."
        }
        if era.isFirstInBlock {
            return "First era in its coverage block; the block edge is a coverage edge, not a detected break."
        }
        guard let boundary = era.boundary else {
            return "Boundary evidence not reported for this era."
        }
        var parts: [String] = []
        if let artist = boundary.hellingerArtist {
            parts.append("Hellinger artist \(decimal(artist, places: 4))")
        }
        if let genre = boundary.hellingerGenre {
            parts.append("Hellinger genre \(decimal(genre, places: 4))")
        }
        if let exact = boundary.recoveryExact {
            parts.append("exact bootstrap recovery \(percent(exact))")
        }
        if let near = boundary.recoveryNear {
            parts.append("within 1 week \(percent(near))")
        }
        return parts.isEmpty
            ? "Boundary evidence not reported for this era."
            : parts.joined(separator: " · ")
    }

    static func drivers(_ family: ListeningErasReport.DriverFamily?, category: String) -> String {
        guard let family else {
            return "\(category) drivers not reported in this file."
        }
        var lines: [String] = []
        for (label, rows) in [("Rising", family.rising), ("Falling", family.falling)] {
            for row in rows {
                var details: [String] = [signedPoints(row.deltaPP)]
                if let low = row.lowPP, let high = row.highPP {
                    details.append("95% CI \(signedPoints(low)) to \(signedPoints(high))")
                }
                if let q = row.qValue {
                    details.append("q=\(decimal(q, places: 3))")
                }
                if let previous = row.previousPlays, let current = row.currentPlays {
                    details.append("plays \(previous) → \(current)")
                }
                if let consistent = row.chronologicalSignConsistent {
                    details.append("chronological sign check \(consistent ? "consistent" : "inconsistent")")
                }
                lines.append("\(label): \(row.name) \(details.joined(separator: ", "))")
            }
        }
        if lines.isEmpty {
            lines.append("No \(category.lowercased()) changes above the materiality threshold reported.")
        }
        if let unknown = family.unknownShareDeltaPP {
            lines.append("Unknown share change: \(signedPoints(unknown))")
        }
        if let tested = family.candidatesTested, let significant = family.significantCount {
            lines.append("Candidates tested: \(tested) · q ≤ 0.1: \(significant)")
        }
        return lines.joined(separator: "\n")
    }

    static func tracks(for era: ListeningErasReport.Era) -> String {
        if !era.isDetailed {
            return "Representative tracks require the full eras.json report."
        }
        guard !era.tracks.isEmpty else {
            return "No safely artist-linked representative tracks reported for this era."
        }
        return era.tracks.map { track in
            var details: [String] = []
            if let artist = track.linkedArtist { details.append(artist) }
            if let plays = track.plays { details.append("\(plays) plays") }
            if let duration = track.durationMs {
                details.append(FormatSupport.formatDuration(milliseconds: duration))
            }
            return details.isEmpty
                ? track.reference
                : "\(track.reference) (\(details.joined(separator: ", ")))"
        }.joined(separator: "\n")
    }

    static func coverage(report: ListeningErasReport) -> String {
        guard !report.eras.isEmpty else { return "" }
        var lines: [String] = []
        if report.gaps.isEmpty {
            lines.append("Coverage gaps: none between modeled eras.")
        } else {
            let descriptions = report.gaps.map { "\($0.span) (\($0.dayCount) days unobserved)" }
            lines.append("Coverage gaps: " + descriptions.joined(separator: " · "))
        }
        if !report.suppressedBlocks.isEmpty {
            let blocks = report.suppressedBlocks.map { block -> String in
                var detail = block.span
                if let weeks = block.supportedWeeks { detail += ", \(weeks) supported weeks" }
                if let plays = block.plays { detail += ", \(plays) plays" }
                if let duration = block.durationMs {
                    detail += ", \(FormatSupport.formatDuration(milliseconds: duration))"
                }
                return detail
            }
            lines.append("Suppressed sparse blocks (not modeled, not bridged): " + blocks.joined(separator: " · "))
        }
        if let observed = report.observedWeeks, let supported = report.supportedWeeks {
            lines.append("Coverage: \(supported) supported of \(observed) observed weeks.")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Small shared UI building blocks

@MainActor
private func makeEyebrowLabel(_ text: String, color: NSColor = EraTone.mutedInk) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
        .font: InsightType.system(9.5, .semibold),
        .foregroundColor: color,
        .kern: 0.7
    ])
    label.translatesAutoresizingMaskIntoConstraints = false
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}

@MainActor
private func makeHairline(axis: HairlineView.Axis = .horizontal, color: NSColor = EraTone.hairlineSoft) -> HairlineView {
    let line = HairlineView(axis: axis, color: color)
    line.translatesAutoresizingMaskIntoConstraints = false
    return line
}

private final class EraCardView: InsightSurfaceView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = EraTone.hairline
        borderWidth = 0.75
        shadowOpacity = 0.032
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class EraPillView: NSView, AppearanceRefreshable {
    private let label = NSTextField(labelWithString: "")
    private let dotView = NSView()
    private var lastTextColor: NSColor = EraTone.secondaryInk
    private var lastBackgroundColor: NSColor = EraTone.unknownFill
    private var lastBorderColor: NSColor? = EraTone.unknownBorder
    private var lastDotColor: NSColor?
    private let horizontalInset: CGFloat
    private let verticalInset: CGFloat
    private var dotNoDotConstraints: (noDot: NSLayoutConstraint, withDot: NSLayoutConstraint)?

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    init(
        text: String = "",
        textColor: NSColor = EraTone.secondaryInk,
        backgroundColor: NSColor = EraTone.unknownFill,
        borderColor: NSColor? = EraTone.unknownBorder,
        dotColor: NSColor? = nil,
        font: NSFont = InsightType.system(10.5, .semibold),
        horizontalInset: CGFloat = 9,
        verticalInset: CGFloat = 3.5
    ) {
        self.horizontalInset = horizontalInset
        self.verticalInset = verticalInset
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        dotView.translatesAutoresizingMaskIntoConstraints = false

        label.font = font
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(dotView)
        addSubview(label)

        let noDot = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset)
        let withDot = label.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 6)
        noDot.priority = .required
        withDot.priority = .required

        NSLayoutConstraint.activate([
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),

            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset),
            label.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset)
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        dotNoDotConstraints = (noDot, withDot)
        configure(text: text, textColor: textColor, backgroundColor: backgroundColor,
                  borderColor: borderColor, dotColor: dotColor, font: font)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(
        text: String,
        textColor: NSColor,
        backgroundColor: NSColor,
        borderColor: NSColor? = nil,
        dotColor: NSColor? = nil,
        font: NSFont? = nil
    ) {
        label.stringValue = text
        lastTextColor = textColor
        lastBackgroundColor = backgroundColor
        lastBorderColor = borderColor
        lastDotColor = dotColor
        if let font { label.font = font }
        applyPalette()
        invalidateIntrinsicContentSize()
    }

    private func applyPalette() {
        label.textColor = lastTextColor
        setLayerBackground(lastBackgroundColor)
        if let border = lastBorderColor {
            setLayerBorder(border)
            layer?.borderWidth = 0.75
        } else {
            layer?.borderWidth = 0
        }
        let hasDot = lastDotColor != nil
        dotView.isHidden = !hasDot
        if let dot = lastDotColor {
            dotView.layer?.backgroundColor = resolvedCGColor(dot)
        }
        if let pair = dotNoDotConstraints {
            pair.noDot.isActive = !hasDot
            pair.withDot.isActive = hasDot
        }
    }

    func refreshAppearance() {
        applyPalette()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

/// Wrapping horizontal layout container that never overflows its parent width.
private final class EraFlowView: NSView {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6
    private var cachedHeight: CGFloat = 0
    private var items: [NSView] = []
    private var placements: [(leading: NSLayoutConstraint, top: NSLayoutConstraint, maxWidth: NSLayoutConstraint)] = []

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ views: [NSView]) {
        if views.count == items.count, zip(views, items).allSatisfy({ $0 === $1 }) { return }
        for existing in items { existing.removeFromSuperview() }
        items = views
        placements = []
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            let leading = view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0)
            let top = view.topAnchor.constraint(equalTo: topAnchor, constant: 0)
            let maxWidth = view.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
            NSLayoutConstraint.activate([leading, top, maxWidth])
            placements.append((leading, top, maxWidth))
        }
        needsLayout = true
        let width = bounds.width > 0 ? bounds.width : 600
        layoutItems(forWidth: width)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight)
    }

    override func layout() {
        super.layout()
        if bounds.width > 0 {
            layoutItems(forWidth: bounds.width)
        }
    }

    func layoutItems(forWidth maxWidth: CGFloat) {
        let usableWidth = max(40, maxWidth)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (index, item) in items.enumerated() where !item.isHidden && index < placements.count {
            let placement = placements[index]
            placement.maxWidth.constant = usableWidth
            var size = item.fittingSize
            if size.width <= 0 || size.height <= 0 {
                size = item.intrinsicContentSize
            }
            let itemWidth = min(max(0, ceil(size.width)), usableWidth)
            let itemHeight = max(20, ceil(size.height))
            if x > 0 && x + itemWidth > usableWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            placement.leading.constant = x
            placement.top.constant = y
            x += itemWidth + horizontalSpacing
            rowHeight = max(rowHeight, itemHeight)
        }
        let totalHeight = items.contains(where: { !$0.isHidden }) ? (y + rowHeight) : 0
        if abs(totalHeight - cachedHeight) > 0.5 {
            cachedHeight = totalHeight
            invalidateIntrinsicContentSize()
        }
    }
}

/// Sleek horizontal pill progress bar for exposure, unknown shares, and boundary metrics.
final class EraProgressBarView: NSView {
    var fraction: Double = 0 {
        didSet {
            needsDisplay = true
            updateAccessibilityValue()
        }
    }
    var fillColor: NSColor = InsightPalette.violet { didSet { needsDisplay = true } }
    var trackColor: NSColor = EraTone.meterTrack { didSet { needsDisplay = true } }
    private let barHeight: CGFloat

    init(height: CGFloat = 6, fillColor: NSColor = InsightPalette.violet, trackColor: NSColor = EraTone.meterTrack) {
        self.barHeight = height
        self.fillColor = fillColor
        self.trackColor = trackColor
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Progress")
        updateAccessibilityValue()
    }

    private func updateAccessibilityValue() {
        setAccessibilityValue(ListeningErasPresentation.percent(min(max(fraction, 0), 1)))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: barHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let radius = bounds.height / 2
        let trackPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        trackColor.setFill()
        trackPath.fill()

        let clamped = min(max(fraction, 0), 1)
        guard clamped > 0 else { return }
        let width = max(bounds.height, bounds.width * CGFloat(clamped))
        let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, width), height: bounds.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        fillColor.setFill()
        fillPath.fill()
    }
}

/// Centered-zero diverging horizontal bar scaled to the driver group's largest magnitude.
final class EraDivergingBarView: NSView {
    var delta: Double = 0 {
        didSet {
            needsDisplay = true
            updateAccessibilityValue()
        }
    }
    var maxMagnitude: Double = 1 { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Listening share change")
        updateAccessibilityValue()
    }

    private func updateAccessibilityValue() {
        setAccessibilityValue(ListeningErasPresentation.signedPoints(delta))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 120, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let barHeight: CGFloat = 7
        let y = (bounds.height - barHeight) / 2
        let trackRect = NSRect(x: 0, y: y, width: bounds.width, height: barHeight)
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: barHeight / 2, yRadius: barHeight / 2)
        EraTone.meterTrack.setFill()
        trackPath.fill()

        let midX = bounds.midX
        let halfWidth = max(1, bounds.width / 2 - 1)
        let norm = maxMagnitude > 0 ? min(abs(delta) / maxMagnitude, 1) : 0

        if norm > 0.001 {
            let length = max(4, halfWidth * CGFloat(norm))
            let barRect: NSRect
            let color: NSColor
            if delta >= 0 {
                barRect = NSRect(x: midX, y: y, width: length, height: barHeight)
                color = EraTone.risingBar
            } else {
                barRect = NSRect(x: midX - length, y: y, width: length, height: barHeight)
                color = EraTone.fallingBar
            }
            let path = NSBezierPath(roundedRect: barRect, xRadius: barHeight / 2, yRadius: barHeight / 2)
            color.setFill()
            path.fill()
        }

        // Crisp center zero line
        EraTone.meterStrong.setFill()
        NSRect(x: midX - 0.5, y: y - 2, width: 1, height: barHeight + 4).fill()
    }
}

// MARK: - Interactive timeline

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
        guard let owner, let window = owner.window else { return .zero }
        let rects = owner.eraRects(in: owner.bounds)
        guard rects.indices.contains(eraIndex) else { return .zero }
        let rectInWindow = owner.convert(rects[eraIndex], to: nil)
        return window.convertToScreen(rectInWindow)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let owner, owner.eras.indices.contains(eraIndex) else { return false }
        owner.window?.makeFirstResponder(owner)
        owner.onSelect?(eraIndex)
        return true
    }

    func update(era: ListeningErasReport.Era, isSelected: Bool) {
        setAccessibilityLabel("\(era.title), \(era.span), \(era.confidenceTitle)")
        setAccessibilityValue(NSNumber(value: isSelected))
        setAccessibilitySelected(isSelected)
        setAccessibilityEnabled(true)
    }
}

final class EraTimelineView: NSView {
    let eras: [ListeningErasReport.Era]
    let gaps: [ListeningErasReport.Gap]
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

    static let preferredHeight: CGFloat = 96

    init(report: ListeningErasReport) {
        eras = report.eras
        gaps = report.gaps
        super.init(frame: .zero)
        wantsLayer = true
        focusRingType = .default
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

    override var focusRingMaskBounds: NSRect { trackRect }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: trackRect, xRadius: 10, yRadius: 10).fill()
    }

    override func accessibilityChildren() -> [Any]? {
        eraAccessibilityElements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        guard let selectedIndex, eraAccessibilityElements.indices.contains(selectedIndex) else { return [] }
        return [eraAccessibilityElements[selectedIndex]]
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window else { return super.accessibilityHitTest(point) }
        let windowPoint = window.convertPoint(fromScreen: point)
        let localPoint = convert(windowPoint, from: nil)
        if let index = eraIndex(at: localPoint), eraAccessibilityElements.indices.contains(index) {
            return eraAccessibilityElements[index]
        }
        return super.accessibilityHitTest(point)
    }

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
        for rect in eraRects(in: bounds) {
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    private var dayBounds: (first: Int, count: Int)? {
        guard let first = eras.map({ $0.start.dayNumber }).min(),
              let last = eras.map({ $0.end.dayNumber }).max(), last >= first else { return nil }
        return (first, last - first + 1)
    }

    private var trackRect: NSRect {
        NSRect(x: 4, y: 8, width: max(1, bounds.width - 8), height: 56)
    }

    private func x(forDay day: Int, first: Int, count: Int, track: NSRect) -> CGFloat {
        track.minX + CGFloat(day - first) / CGFloat(count) * track.width
    }

    func eraRects(in bounds: NSRect) -> [NSRect] {
        guard let dayBounds else { return [] }
        let track = trackRect
        _ = bounds
        return eras.map { era in
            let x1 = x(forDay: era.start.dayNumber, first: dayBounds.first, count: dayBounds.count, track: track)
            let x2 = x(forDay: era.end.dayNumber + 1, first: dayBounds.first, count: dayBounds.count, track: track)
            return NSRect(x: x1 + 1.5, y: track.minY + 1.5, width: max(6, x2 - x1 - 3), height: track.height - 3)
        }
    }

    func gapRects(in bounds: NSRect) -> [NSRect] {
        guard let dayBounds else { return [] }
        let track = trackRect
        _ = bounds
        return gaps.map { gap in
            let x1 = x(forDay: gap.start.dayNumber, first: dayBounds.first, count: dayBounds.count, track: track)
            let x2 = x(forDay: gap.end.dayNumber + 1, first: dayBounds.first, count: dayBounds.count, track: track)
            return NSRect(x: x1, y: track.minY, width: max(2, x2 - x1), height: track.height)
        }
    }

    func eraIndex(at point: NSPoint) -> Int? {
        guard trackRect.contains(point) else { return nil }
        let rects = eraRects(in: bounds)
        for (index, rect) in rects.enumerated() where rect.contains(point) {
            return index
        }
        var closest: (index: Int, distance: CGFloat)?
        for (index, rect) in rects.enumerated() {
            let distance = abs(point.x - rect.midX)
            if distance <= 4, distance < (closest?.distance ?? .greatestFiniteMagnitude) {
                closest = (index, distance)
            }
        }
        return closest?.index
    }

    func selectFromPointer(_ point: NSPoint) {
        if let index = eraIndex(at: point) {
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
        case 36 where selectedIndex == nil:
            onSelect?(0)
            return true
        default:
            return false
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
        if let hit, eras.indices.contains(hit) {
            let era = eras[hit]
            toolTip = "\(era.title) · \(era.span) · \(era.confidenceTitle)"
        } else if let gapIdx = gapRects(in: bounds).firstIndex(where: { $0.contains(point) }),
                  gaps.indices.contains(gapIdx) {
            let gap = gaps[gapIdx]
            toolTip = "Coverage gap · \(gap.span) (\(gap.dayCount) days unobserved)"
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

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard dayBounds != nil else { return }
        let track = trackRect
        let clip = NSBezierPath(roundedRect: track, xRadius: 10, yRadius: 10)
        EraTone.gapFill.setFill()
        clip.fill()
        EraTone.hairlineSoft.setStroke()
        clip.lineWidth = 1
        clip.stroke()

        // Gaps are hatched so they read as unobserved time, never as an era.
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        let gapRects = gapRects(in: bounds)
        for (index, rect) in gapRects.enumerated() {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: rect).addClip()
            EraTone.gapFill.setFill()
            rect.fill()
            EraTone.hatchStroke.setStroke()
            let hatch = NSBezierPath()
            hatch.lineWidth = 1
            var x = rect.minX - rect.height
            while x < rect.maxX + rect.height {
                hatch.move(to: NSPoint(x: x, y: rect.maxY))
                hatch.line(to: NSPoint(x: x + rect.height, y: rect.minY))
                x += 7
            }
            hatch.stroke()
            NSGraphicsContext.restoreGraphicsState()
            if rect.width >= 60, gaps.indices.contains(index) {
                let label = "Gap · \(gaps[index].dayCount)d"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: InsightType.system(10, .semibold),
                    .foregroundColor: EraTone.secondaryInk
                ]
                let textSize = (label as NSString).size(withAttributes: attrs)
                let pillRect = NSRect(
                    x: rect.midX - textSize.width / 2 - 6,
                    y: rect.midY - 9,
                    width: textSize.width + 12,
                    height: 18
                )
                let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)
                InsightPalette.surface.withAlphaComponent(0.92).setFill()
                pillPath.fill()
                EraTone.hairline.setStroke()
                pillPath.lineWidth = 0.75
                pillPath.stroke()
                (label as NSString).draw(
                    at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
                    withAttributes: attrs
                )
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        // Modeled era blocks
        let rects = eraRects(in: bounds)
        for (index, rect) in rects.enumerated() where eras.indices.contains(index) {
            let era = eras[index]
            let selected = selectedIndex == index
            let hovered = hoveredIndex == index
            let confStyle = EraTone.confidenceStyle(for: era.confidence)

            let fill: NSColor = selected
                ? InsightPalette.violet
                : (hovered ? InsightPalette.violet.withAlphaComponent(0.22) : InsightPalette.violet.withAlphaComponent(0.11))
            let stroke: NSColor = selected
                ? InsightPalette.violetDeep
                : (hovered ? InsightPalette.violet : InsightPalette.violetBorder)
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            fill.setFill()
            path.fill()

            // Subtle bottom confidence indicator stripe for unselected eras
            if !selected && rect.width >= 20 {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                confStyle.stripe.withAlphaComponent(0.85).setFill()
                NSRect(x: rect.minX, y: rect.maxY - 3, width: rect.width, height: 3).fill()
                NSGraphicsContext.restoreGraphicsState()
            }

            stroke.setStroke()
            path.lineWidth = selected ? 1.5 : 1
            path.stroke()

            if rect.width >= 38 {
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                style.lineBreakMode = .byTruncatingTail
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: InsightType.system(11.5, selected ? .semibold : .medium),
                    .foregroundColor: selected ? NSColor.white : InsightPalette.violetDeep,
                    .paragraphStyle: style
                ]
                let showSub = rect.width >= 82 && era.supportedWeeks != nil
                if showSub, let weeks = era.supportedWeeks {
                    (era.title as NSString).draw(
                        in: NSRect(x: rect.minX + 4, y: rect.minY + 12, width: rect.width - 8, height: 16),
                        withAttributes: titleAttrs
                    )
                    let subAttrs: [NSAttributedString.Key: Any] = [
                        .font: InsightType.digits(10, .medium),
                        .foregroundColor: selected
                            ? NSColor.white.withAlphaComponent(0.85)
                            : EraTone.secondaryInk,
                        .paragraphStyle: style
                    ]
                    ("\(weeks) wk" as NSString).draw(
                        in: NSRect(x: rect.minX + 4, y: rect.minY + 29, width: rect.width - 8, height: 14),
                        withAttributes: subAttrs
                    )
                } else {
                    (era.title as NSString).draw(
                        in: NSRect(x: rect.minX + 3, y: rect.midY - 8, width: rect.width - 6, height: 16),
                        withAttributes: titleAttrs
                    )
                }
            }
        }

        // Readable date ticks anchored to reported era edges (never inferred dates).
        drawDateTicks(track: track, eraRects: rects)
    }

    private func drawDateTicks(track: NSRect, eraRects: [NSRect]) {
        guard let first = eras.first, let last = eras.last else { return }
        let tickY = track.maxY + 2
        let labelY = track.maxY + 9
        let spansYears = first.start.year != last.end.year

        let leftAttrs: [NSAttributedString.Key: Any] = [
            .font: InsightType.digits(10.5, .medium),
            .foregroundColor: EraTone.mutedInk
        ]
        let rightStyle = NSMutableParagraphStyle()
        rightStyle.alignment = .right
        let rightAttrs: [NSAttributedString.Key: Any] = [
            .font: InsightType.digits(10.5, .medium),
            .foregroundColor: EraTone.mutedInk,
            .paragraphStyle: rightStyle
        ]
        let midStyle = NSMutableParagraphStyle()
        midStyle.alignment = .center
        let midAttrs: [NSAttributedString.Key: Any] = [
            .font: InsightType.digits(10, .regular),
            .foregroundColor: EraTone.mutedInk,
            .paragraphStyle: midStyle
        ]

        let leftText = first.start.monthDayYear
        let rightText = last.end.monthDayYear
        let leftWidth = (leftText as NSString).size(withAttributes: leftAttrs).width
        let rightWidth = (rightText as NSString).size(withAttributes: rightAttrs).width

        // Subtle edge tick marks
        EraTone.hairline.setFill()
        NSRect(x: track.minX + 1, y: tickY, width: 1, height: 5).fill()
        NSRect(x: track.maxX - 2, y: tickY, width: 1, height: 5).fill()

        (leftText as NSString).draw(
            in: NSRect(x: track.minX, y: labelY, width: leftWidth + 4, height: 15),
            withAttributes: leftAttrs
        )
        (rightText as NSString).draw(
            in: NSRect(x: track.maxX - rightWidth - 4, y: labelY, width: rightWidth + 4, height: 15),
            withAttributes: rightAttrs
        )

        // Intermediate era boundary ticks when space allows without overlapping
        var lastOccupiedRight = track.minX + leftWidth + 14
        let rightLimit = track.maxX - rightWidth - 14
        for (index, rect) in eraRects.enumerated() where index > 0 && eras.indices.contains(index) {
            let era = eras[index]
            let label = spansYears
                ? "\(CivilDate.monthNames[era.start.month - 1]) '\(era.start.year % 100)"
                : era.start.shortMonthDay
            let width = (label as NSString).size(withAttributes: midAttrs).width
            let centerX = rect.minX
            let labelLeft = centerX - width / 2
            let labelRight = centerX + width / 2
            if labelLeft >= lastOccupiedRight && labelRight <= rightLimit {
                EraTone.hairline.setFill()
                NSRect(x: centerX - 0.5, y: tickY, width: 1, height: 4).fill()
                (label as NSString).draw(
                    in: NSRect(x: labelLeft - 2, y: labelY, width: width + 4, height: 15),
                    withAttributes: midAttrs
                )
                lastOccupiedRight = labelRight + 14
            }
        }
    }

    private func updateAccessibility() {
        if let selectedIndex, eras.indices.contains(selectedIndex) {
            let era = eras[selectedIndex]
            setAccessibilityValue("\(era.title), \(era.span)")
        } else if eras.isEmpty {
            setAccessibilityValue("No modeled eras")
        } else {
            setAccessibilityValue("No era selected")
        }
        for (index, element) in eraAccessibilityElements.enumerated() where eras.indices.contains(index) {
            element.update(era: eras[index], isSelected: selectedIndex == index)
        }
    }
}

// MARK: - Coverage summary pill bar

final class EraCoveragePillRow: NSView {
    private let flow = EraFlowView()
    private(set) var pills: [EraPillView] = []
    private(set) var summaryText: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(flow)
        NSLayoutConstraint.activate([
            flow.leadingAnchor.constraint(equalTo: leadingAnchor),
            flow.trailingAnchor.constraint(equalTo: trailingAnchor),
            flow.topAnchor.constraint(equalTo: topAnchor),
            flow.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(report: ListeningErasReport) {
        guard !report.eras.isEmpty else {
            pills = []
            summaryText = ""
            flow.setItems([])
            return
        }
        var built: [EraPillView] = []

        if let observed = report.observedWeeks, let supported = report.supportedWeeks {
            let pill = EraPillView(
                text: "\(supported) of \(observed) weeks supported",
                textColor: EraTone.secondaryInk,
                backgroundColor: InsightPalette.surfaceMuted,
                borderColor: EraTone.unknownBorder,
                dotColor: InsightPalette.violet,
                font: InsightType.digits(11, .medium),
                horizontalInset: 9,
                verticalInset: 3.5
            )
            pill.toolTip = "Modeled coverage: \(supported) supported of \(observed) observed weeks."
            built.append(pill)
        }

        if report.gaps.isEmpty {
            let pill = EraPillView(
                text: "No coverage gaps",
                textColor: EraTone.risingText,
                backgroundColor: EraTone.risingFill,
                borderColor: EraTone.risingBorder,
                font: InsightType.system(11, .medium),
                horizontalInset: 9,
                verticalInset: 3.5
            )
            pill.toolTip = "Coverage gaps: none between modeled eras."
            built.append(pill)
        } else if report.gaps.count <= 2 {
            for gap in report.gaps {
                let pill = EraPillView(
                    text: "Gap · \(gap.span) (\(gap.dayCount)d)",
                    textColor: EraTone.secondaryInk,
                    backgroundColor: EraTone.gapFill,
                    borderColor: EraTone.mediumBorder,
                    dotColor: EraTone.unknownBar,
                    font: InsightType.digits(11, .medium),
                    horizontalInset: 9,
                    verticalInset: 3.5
                )
                pill.toolTip = "Coverage gap: \(gap.span) (\(gap.dayCount) days unobserved)"
                built.append(pill)
            }
        } else {
            let totalDays = report.gaps.reduce(0) { $0 + $1.dayCount }
            let pill = EraPillView(
                text: "\(report.gaps.count) coverage gaps · \(totalDays)d unobserved",
                textColor: EraTone.secondaryInk,
                backgroundColor: EraTone.gapFill,
                borderColor: EraTone.mediumBorder,
                dotColor: EraTone.unknownBar,
                font: InsightType.digits(11, .medium),
                horizontalInset: 9,
                verticalInset: 3.5
            )
            pill.toolTip = report.gaps.map { "\($0.span) (\($0.dayCount) days)" }.joined(separator: "\n")
            built.append(pill)
        }

        if !report.suppressedBlocks.isEmpty {
            if report.suppressedBlocks.count == 1, let block = report.suppressedBlocks.first {
                var detail = "Suppressed · \(block.span)"
                var meta: [String] = []
                if let weeks = block.supportedWeeks { meta.append("\(weeks) wk") }
                if let plays = block.plays { meta.append("\(ListeningErasPresentation.groupedInteger(plays)) plays") }
                if let duration = block.durationMs {
                    meta.append(FormatSupport.formatDuration(milliseconds: duration))
                }
                if !meta.isEmpty { detail += " · " + meta.joined(separator: ", ") }
                let pill = EraPillView(
                    text: detail,
                    textColor: EraTone.lowText,
                    backgroundColor: EraTone.lowFill,
                    borderColor: EraTone.lowBorder,
                    font: InsightType.digits(11, .medium),
                    horizontalInset: 9,
                    verticalInset: 3.5
                )
                pill.toolTip = "Suppressed sparse block (not modeled, not bridged): \(block.span)"
                built.append(pill)
            } else {
                let pill = EraPillView(
                    text: "\(report.suppressedBlocks.count) suppressed sparse blocks",
                    textColor: EraTone.lowText,
                    backgroundColor: EraTone.lowFill,
                    borderColor: EraTone.lowBorder,
                    font: InsightType.system(11, .medium),
                    horizontalInset: 9,
                    verticalInset: 3.5
                )
                pill.toolTip = "Suppressed sparse blocks (not modeled, not bridged):\n" + report.suppressedBlocks.map(\.span).joined(separator: "\n")
                built.append(pill)
            }
        }

        pills = built
        summaryText = ListeningErasPresentation.coverage(report: report)
        flow.setItems(built)
    }
}

// MARK: - Selected Era Hero Card

final class EraStatCellView: NSView, AppearanceRefreshable {
    private let dotView = NSView()
    private let captionLabel: NSTextField
    let valueLabel = NSTextField(labelWithString: "—")
    let footnoteLabel = NSTextField(labelWithString: "")
    private let caption: String
    private let lastCaptionAccent: Bool

    init(caption: String, accent: Bool = false) {
        self.caption = caption
        self.lastCaptionAccent = accent
        self.captionLabel = makeEyebrowLabel(caption, color: accent ? InsightPalette.violetDeep : EraTone.mutedInk)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        dotView.isHidden = !accent
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.layer?.backgroundColor = resolvedCGColor(InsightPalette.violet)

        let headerRow = NSStackView(views: accent ? [dotView, captionLabel] : [captionLabel])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = InsightType.digits(accent ? 23 : 20, .semibold)
        valueLabel.textColor = accent ? InsightPalette.violetDeep : InsightPalette.graphite
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        footnoteLabel.font = InsightType.system(11, .regular)
        footnoteLabel.textColor = EraTone.mutedInk
        footnoteLabel.lineBreakMode = .byTruncatingTail
        footnoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footnoteLabel.translatesAutoresizingMaskIntoConstraints = false
        footnoteLabel.isHidden = true

        let stack = NSStackView(views: [headerRow, valueLabel, footnoteLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.setCustomSpacing(2, after: valueLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            valueLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            footnoteLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: String, footnote: String? = nil) {
        valueLabel.stringValue = value
        if let footnote, !footnote.isEmpty {
            footnoteLabel.stringValue = footnote
            footnoteLabel.isHidden = false
            setAccessibilityLabel("\(caption), \(value), \(footnote)")
        } else {
            footnoteLabel.stringValue = ""
            footnoteLabel.isHidden = true
            setAccessibilityLabel("\(caption), \(value)")
        }
    }
    func refreshAppearance() {
        dotView.layer?.backgroundColor = resolvedCGColor(InsightPalette.violet)
        captionLabel.textColor = lastCaptionAccent ? InsightPalette.violetDeep : EraTone.mutedInk
        valueLabel.textColor = lastCaptionAccent ? InsightPalette.violetDeep : InsightPalette.graphite
        footnoteLabel.textColor = EraTone.mutedInk
    }

}

final class EraHeroCardView: NSView {
    private let card = EraCardView()
    let titleLabel = NSTextField(labelWithString: "")
    let confidenceLabel = EraPillView(text: "Confidence not reported")
    let spanLabel = NSTextField(labelWithString: "")
    let weeksMetric = EraStatCellView(caption: "Supported weeks", accent: true)
    let durationMetric = EraStatCellView(caption: "Recorded time")
    let playsMetric = EraStatCellView(caption: "Plays")
    let fourthMetric = EraStatCellView(caption: "Span coverage")

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        titleLabel.font = InsightType.system(23, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        confidenceLabel.setContentHuggingPriority(.required, for: .horizontal)
        confidenceLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        spanLabel.font = InsightType.digits(12.5, .medium)
        spanLabel.textColor = EraTone.secondaryInk
        spanLabel.alignment = .right
        spanLabel.lineBreakMode = .byTruncatingTail
        spanLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spanLabel.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(titleLabel)
        topRow.addSubview(confidenceLabel)
        topRow.addSubview(spanLabel)

        let divider = makeHairline()

        let statsGrid = EraUniformRowView(
            items: [weeksMetric, durationMetric, playsMetric, fourthMetric],
            dividerColor: EraTone.hairlineSoft
        )

        let stack = NSStackView(views: [topRow, divider, statsGrid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 15
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),

            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statsGrid.widthAnchor.constraint(equalTo: stack.widthAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: topRow.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),

            confidenceLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            confidenceLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            spanLabel.leadingAnchor.constraint(greaterThanOrEqualTo: confidenceLabel.trailingAnchor, constant: 12),
            spanLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            spanLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(era: ListeningErasReport.Era) {
        titleLabel.stringValue = era.title
        let style = EraTone.confidenceStyle(for: era.confidence)
        confidenceLabel.configure(
            text: era.confidenceTitle,
            textColor: style.text,
            backgroundColor: style.fill,
            borderColor: style.border,
            dotColor: style.stripe
        )
        spanLabel.stringValue = "\(era.span) · \(era.dayCount) days"
        spanLabel.toolTip = "\(era.span) (\(era.dayCount) calendar days)"

        if let weeks = era.supportedWeeks {
            let weekNote = era.calendarWeeks.map { "of \($0) calendar wk" }
            weeksMetric.update(value: "\(weeks)", footnote: weekNote)
        } else {
            weeksMetric.update(value: "—", footnote: "Not reported")
        }

        if let duration = era.durationMs {
            durationMetric.update(value: FormatSupport.formatDuration(milliseconds: duration), footnote: "Recorded audio")
        } else {
            durationMetric.update(value: "—", footnote: "Not reported")
        }

        if let plays = era.plays {
            playsMetric.update(value: ListeningErasPresentation.groupedInteger(plays), footnote: "Total plays")
        } else {
            playsMetric.update(value: "—", footnote: "Not reported")
        }

        if let fraction = era.weekCoverageFraction, let weeks = era.supportedWeeks, let calWeeks = era.calendarWeeks {
            fourthMetric.update(
                value: String(format: "%.0f%%", fraction * 100),
                footnote: "\(weeks) / \(calWeeks) weeks"
            )
        } else {
            fourthMetric.update(
                value: "\(era.dayCount)d",
                footnote: "Calendar span"
            )
        }
    }
}

/// Evenly spaced 4-column stat strip with subtle vertical dividers, switching to 2x2 when narrow.
private final class EraUniformRowView: NSView, AppearanceRefreshable {
    private let items: [NSView]
    private let dividers: [NSView]
    private let dividerColor: NSColor
    private var cachedHeight: CGFloat = 52

    override var isFlipped: Bool { true }

    init(items: [NSView], dividerColor: NSColor) {
        self.items = items
        self.dividerColor = dividerColor
        self.dividers = (0..<max(0, items.count - 1)).map { _ in
            let v = NSView()
            v.wantsLayer = true
            return v
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for divider in dividers { addSubview(divider) }
        for item in items {
            item.translatesAutoresizingMaskIntoConstraints = true
            addSubview(item)
        }
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        for divider in dividers {
            divider.layer?.backgroundColor = resolvedCGColor(dividerColor)
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let useTwoRows = bounds.width < 460 && items.count == 4
        let cols = useTwoRows ? 2 : items.count
        let rows = (items.count + cols - 1) / cols
        let hGap: CGFloat = 24
        let vGap: CGFloat = 14
        let colWidth = max(60, (bounds.width - CGFloat(cols - 1) * hGap) / CGFloat(cols))

        var rowHeights = [CGFloat](repeating: 44, count: rows)
        for (i, item) in items.enumerated() {
            let row = i / cols
            let fit = item.fittingSize
            rowHeights[row] = max(rowHeights[row], fit.height)
        }

        var y: CGFloat = 0
        for row in 0..<rows {
            let rh = rowHeights[row]
            for col in 0..<cols {
                let idx = row * cols + col
                guard idx < items.count else { continue }
                let x = CGFloat(col) * (colWidth + hGap)
                items[idx].frame = NSRect(x: x, y: y, width: colWidth, height: rh)
                if idx < dividers.count {
                    let showDivider = col < cols - 1
                    dividers[idx].isHidden = !showDivider
                    if showDivider {
                        dividers[idx].frame = NSRect(x: x + colWidth + hGap / 2, y: y + 4, width: 1, height: max(12, rh - 8))
                    }
                }
            }
            y += rh + (row < rows - 1 ? vGap : 0)
        }

        if abs(y - cachedHeight) > 0.5 {
            cachedHeight = y
            invalidateIntrinsicContentSize()
        }
    }
}

// MARK: - Attribution & Exposure Card

final class EraExposureBarRow: NSView {
    let captionLabel: NSTextField
    let valueLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let bar: EraProgressBarView

    init(caption: String, barColor: NSColor, showEntityName: Bool) {
        captionLabel = NSTextField(labelWithString: caption)
        bar = EraProgressBarView(height: 7, fillColor: barColor)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        captionLabel.font = InsightType.system(11.5, .medium)
        captionLabel.textColor = EraTone.mutedInk
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        captionLabel.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = InsightType.digits(12.5, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = InsightType.system(13.5, .semibold)
        detailLabel.textColor = InsightPalette.graphite
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.isHidden = !showEntityName

        let topLine = NSView()
        topLine.translatesAutoresizingMaskIntoConstraints = false
        topLine.addSubview(captionLabel)
        topLine.addSubview(valueLabel)
        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: topLine.leadingAnchor),
            captionLabel.topAnchor.constraint(equalTo: topLine.topAnchor),
            captionLabel.bottomAnchor.constraint(equalTo: topLine.bottomAnchor),
            captionLabel.trailingAnchor.constraint(lessThanOrEqualTo: valueLabel.leadingAnchor, constant: -8),
            valueLabel.trailingAnchor.constraint(equalTo: topLine.trailingAnchor),
            valueLabel.firstBaselineAnchor.constraint(equalTo: captionLabel.firstBaselineAnchor)
        ])

        var arranged: [NSView] = [topLine]
        if showEntityName { arranged.append(detailLabel) }
        arranged.append(bar)

        let stack = NSStackView(views: arranged)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = showEntityName ? 4 : 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        var constraints: [NSLayoutConstraint] = [
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            topLine.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ]
        if showEntityName {
            constraints.append(detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(name: String? = nil, fraction: Double, barColor: NSColor? = nil) {
        if let name {
            detailLabel.stringValue = name
            detailLabel.toolTip = name
            detailLabel.isHidden = false
        }
        valueLabel.stringValue = ListeningErasPresentation.percent(fraction)
        bar.fraction = fraction
        if let barColor { bar.fillColor = barColor }
        let label = name.map { "\($0), \(valueLabel.stringValue)" } ?? valueLabel.stringValue
        bar.setAccessibilityLabel("\(captionLabel.stringValue), \(label)")
    }
}

private final class EraTwoColumnView: NSView {
    private let left: NSView
    private let right: NSView
    private let divider = makeHairline(axis: .vertical, color: EraTone.hairlineSoft)
    private let threshold: CGFloat
    private var cachedHeight: CGFloat = 110

    override var isFlipped: Bool { true }

    init(left: NSView, right: NSView, threshold: CGFloat = 520) {
        self.left = left
        self.right = right
        self.threshold = threshold
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        left.translatesAutoresizingMaskIntoConstraints = true
        right.translatesAutoresizingMaskIntoConstraints = true
        divider.translatesAutoresizingMaskIntoConstraints = true
        addSubview(left)
        addSubview(divider)
        addSubview(right)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let showLeft = !left.isHidden
        let showRight = !right.isHidden
        guard showLeft || showRight else {
            if cachedHeight != 0 {
                cachedHeight = 0
                invalidateIntrinsicContentSize()
            }
            return
        }

        let newHeight: CGFloat
        if showLeft && showRight && bounds.width >= threshold {
            let gap: CGFloat = 32
            let colW = (bounds.width - gap) / 2
            left.frame = NSRect(x: 0, y: 0, width: colW, height: max(left.frame.height, 200))
            let lh = left.fittingSize.height
            right.frame = NSRect(x: colW + gap, y: 0, width: colW, height: max(right.frame.height, 200))
            let rh = right.fittingSize.height
            let maxH = max(lh, rh)
            left.frame = NSRect(x: 0, y: 0, width: colW, height: lh)
            right.frame = NSRect(x: colW + gap, y: 0, width: colW, height: rh)
            divider.isHidden = false
            divider.frame = NSRect(x: colW + gap / 2, y: 2, width: 1, height: max(12, maxH - 4))
            newHeight = maxH
        } else {
            divider.isHidden = true
            var y: CGFloat = 0
            if showLeft {
                let lh = left.fittingSize.height
                left.frame = NSRect(x: 0, y: y, width: bounds.width, height: lh)
                y += lh
                if showRight { y += 16 }
            }
            if showRight {
                let rh = right.fittingSize.height
                right.frame = NSRect(x: 0, y: y, width: bounds.width, height: rh)
                y += rh
            }
            newHeight = y
        }

        if abs(newHeight - cachedHeight) > 0.5 {
            cachedHeight = newHeight
            invalidateIntrinsicContentSize()
        }
    }
}

final class EraAttributionCardView: NSView {
    private let card = EraCardView()
    private let heading = makeEyebrowLabel("Attribution & exposure")
    let topArtistRow = EraExposureBarRow(caption: "Top known artist", barColor: InsightPalette.violet, showEntityName: true)
    let topGenreRow = EraExposureBarRow(caption: "Top known genre", barColor: EraTone.genreBar, showEntityName: true)
    let unknownArtistRow = EraExposureBarRow(caption: "Unknown artist share", barColor: EraTone.unknownBar, showEntityName: false)
    let unknownGenreRow = EraExposureBarRow(caption: "Unknown genre share", barColor: EraTone.unknownBar, showEntityName: false)
    private let leftColumn = NSStackView()
    private let rightColumn = NSStackView()
    private let twoColumn: EraTwoColumnView
    private let metricsDivider = makeHairline()
    private let metricsFlow = EraFlowView()
    private(set) var metricPills: [EraPillView] = []
    private var metricPillsCache: [Int: [EraPillView]] = [:]
    let emptyLabel = NSTextField(wrappingLabelWithString: "")

    init() {
        twoColumn = EraTwoColumnView(left: leftColumn, right: rightColumn, threshold: 500)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let leftEyebrow = makeEyebrowLabel("Leading exposure")
        leftColumn.orientation = .vertical
        leftColumn.alignment = .leading
        leftColumn.spacing = 12
        leftColumn.addArrangedSubview(leftEyebrow)
        leftColumn.addArrangedSubview(topArtistRow)
        leftColumn.addArrangedSubview(topGenreRow)
        leftColumn.setCustomSpacing(8, after: leftEyebrow)
        for v in leftColumn.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: leftColumn.widthAnchor).isActive = true
        }

        let rightEyebrow = makeEyebrowLabel("Unattributed share")
        rightColumn.orientation = .vertical
        rightColumn.alignment = .leading
        rightColumn.spacing = 14
        rightColumn.addArrangedSubview(rightEyebrow)
        rightColumn.addArrangedSubview(unknownArtistRow)
        rightColumn.addArrangedSubview(unknownGenreRow)
        rightColumn.setCustomSpacing(10, after: rightEyebrow)
        for v in rightColumn.arrangedSubviews {
            v.widthAnchor.constraint(equalTo: rightColumn.widthAnchor).isActive = true
        }

        emptyLabel.font = InsightType.system(12.5, .regular)
        emptyLabel.textColor = EraTone.secondaryInk
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.stringValue = "Attribution and concentration details are not included in this report."
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.isHidden = true

        metricsFlow.horizontalSpacing = 8
        metricsFlow.verticalSpacing = 6

        let stack = NSStackView(views: [heading, twoColumn, emptyLabel, metricsDivider, metricsFlow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),

            heading.widthAnchor.constraint(equalTo: stack.widthAnchor),
            twoColumn.widthAnchor.constraint(equalTo: stack.widthAnchor),
            emptyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            metricsDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            metricsFlow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(era: ListeningErasReport.Era) {
        let hasLeft = era.topArtist != nil || era.topGenre != nil
        let hasRight = era.unknownArtistShare != nil || era.unknownGenreShare != nil

        leftColumn.isHidden = !hasLeft
        if let artist = era.topArtist {
            topArtistRow.isHidden = false
            topArtistRow.update(name: artist.name, fraction: artist.fraction)
        } else {
            topArtistRow.isHidden = true
        }
        if let genre = era.topGenre {
            topGenreRow.isHidden = false
            topGenreRow.update(name: genre.name, fraction: genre.fraction)
        } else {
            topGenreRow.isHidden = true
        }

        rightColumn.isHidden = !hasRight
        if let unknownArtist = era.unknownArtistShare {
            unknownArtistRow.isHidden = false
            unknownArtistRow.update(fraction: unknownArtist)
        } else {
            unknownArtistRow.isHidden = true
        }
        if let unknownGenre = era.unknownGenreShare {
            unknownGenreRow.isHidden = false
            unknownGenreRow.update(fraction: unknownGenre)
        } else {
            unknownGenreRow.isHidden = true
        }

        twoColumn.isHidden = !hasLeft && !hasRight
        twoColumn.needsLayout = true

        let pills: [EraPillView]
        if let cached = metricPillsCache[era.index] {
            pills = cached
        } else {
            var built: [EraPillView] = []
            if let effective = era.effectiveArtists {
                built.append(makeMetricPill(label: "Effective known artists", value: ListeningErasPresentation.decimal(effective, places: 1)))
            }
            if let hhi = era.artistHHI {
                built.append(makeMetricPill(label: "Artist HHI (known)", value: ListeningErasPresentation.decimal(hhi, places: 3)))
            }
            if let top1 = era.topOneArtistShare, era.topArtist == nil || abs(top1 - (era.topArtist?.fraction ?? -1)) > 0.0005 {
                built.append(makeMetricPill(label: "Top-1 known share", value: ListeningErasPresentation.percent(top1)))
            }
            pills = built
            metricPillsCache[era.index] = built
        }
        metricPills = pills
        metricsFlow.setItems(pills)
        metricsDivider.isHidden = pills.isEmpty || (!hasLeft && !hasRight)
        metricsFlow.isHidden = pills.isEmpty

        let hasAny = hasLeft || hasRight || !pills.isEmpty
        emptyLabel.isHidden = hasAny
    }

    private func makeMetricPill(label: String, value: String) -> EraPillView {
        EraPillView(
            text: "\(label): \(value)",
            textColor: EraTone.secondaryInk,
            backgroundColor: EraTone.tileFill,
            borderColor: EraTone.hairlineSoft,
            font: InsightType.digits(11.5, .medium),
            horizontalInset: 10,
            verticalInset: 4
        )
    }
}

// MARK: - Driver Rows & Card

final class EraDriverRowView: NSView {
    let directionBadge = EraPillView()
    let nameLabel = NSTextField(labelWithString: "")
    let barView = EraDivergingBarView()
    let deltaLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let isRising: Bool
    let driverName: String
    let deltaPP: Double

    init(driver: ListeningErasReport.Driver, isRising: Bool, maxMagnitude: Double) {
        self.isRising = isRising
        self.driverName = driver.name
        self.deltaPP = driver.deltaPP
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        directionBadge.configure(
            text: isRising ? "Rising" : "Falling",
            textColor: isRising ? EraTone.risingText : EraTone.fallingText,
            backgroundColor: isRising ? EraTone.risingFill : EraTone.fallingFill,
            borderColor: isRising ? EraTone.risingBorder : EraTone.fallingBorder,
            font: InsightType.system(10, .semibold)
        )
        directionBadge.setContentHuggingPriority(.required, for: .horizontal)
        directionBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        nameLabel.stringValue = driver.name
        nameLabel.toolTip = driver.name
        nameLabel.font = InsightType.system(13.5, .semibold)
        nameLabel.textColor = InsightPalette.graphite
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        barView.delta = driver.deltaPP
        barView.maxMagnitude = maxMagnitude
        barView.setAccessibilityLabel("\(driver.name) \(ListeningErasPresentation.signedPoints(driver.deltaPP))")
        barView.setContentHuggingPriority(.required, for: .horizontal)
        barView.setContentCompressionResistancePriority(.required, for: .horizontal)

        deltaLabel.stringValue = ListeningErasPresentation.signedPoints(driver.deltaPP)
        deltaLabel.font = InsightType.digits(13, .semibold)
        deltaLabel.textColor = isRising ? EraTone.risingText : EraTone.fallingText
        deltaLabel.alignment = .right
        deltaLabel.setContentHuggingPriority(.required, for: .horizontal)
        deltaLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        deltaLabel.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSView()
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(directionBadge)
        topRow.addSubview(nameLabel)
        topRow.addSubview(barView)
        topRow.addSubview(deltaLabel)

        detailLabel.attributedStringValue = Self.buildDetailAttributedString(for: driver)
        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(topRow)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            topRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            topRow.topAnchor.constraint(equalTo: topAnchor, constant: 10),

            directionBadge.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            directionBadge.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            directionBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 54),
            directionBadge.topAnchor.constraint(greaterThanOrEqualTo: topRow.topAnchor),
            directionBadge.bottomAnchor.constraint(equalTo: topRow.bottomAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: directionBadge.trailingAnchor, constant: 10),
            nameLabel.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: barView.leadingAnchor, constant: -12),

            barView.trailingAnchor.constraint(equalTo: deltaLabel.leadingAnchor, constant: -10),
            barView.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            barView.widthAnchor.constraint(equalToConstant: 120),
            barView.heightAnchor.constraint(equalToConstant: 14),

            deltaLabel.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            deltaLabel.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            deltaLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 74),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 4),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func buildDetailAttributedString(for driver: ListeningErasReport.Driver) -> NSAttributedString {
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: InsightType.digits(11.5, .regular),
            .foregroundColor: EraTone.secondaryInk
        ]
        let sepAttrs: [NSAttributedString.Key: Any] = [
            .font: InsightType.system(11.5, .regular),
            .foregroundColor: EraTone.mutedInk
        ]
        let result = NSMutableAttributedString()

        func appendPart(_ text: String, attrs: [NSAttributedString.Key: Any] = baseAttrs) {
            if result.length > 0 {
                result.append(NSAttributedString(string: "  ·  ", attributes: sepAttrs))
            }
            result.append(NSAttributedString(string: text, attributes: attrs))
        }

        if let previous = driver.previousPlays, let current = driver.currentPlays {
            appendPart("plays \(ListeningErasPresentation.groupedInteger(previous)) → \(ListeningErasPresentation.groupedInteger(current))")
        }
        if let low = driver.lowPP, let high = driver.highPP {
            appendPart("95% CI \(ListeningErasPresentation.signedPoints(low)) to \(ListeningErasPresentation.signedPoints(high))")
        }
        if let q = driver.qValue {
            appendPart("q=\(ListeningErasPresentation.decimal(q, places: 3))")
        }
        if let consistent = driver.chronologicalSignConsistent {
            let text = consistent ? "sign check consistent" : "sign check inconsistent"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: InsightType.system(11.5, consistent ? .regular : .semibold),
                .foregroundColor: consistent ? EraTone.secondaryInk : EraTone.lowText
            ]
            appendPart(text, attrs: attrs)
        }
        return result
    }
}

final class EraDriversCardView: NSView {
    private let card = EraCardView()
    private let heading: NSTextField
    private let countBadge = EraPillView()
    private let rowsStack = NSStackView()
    let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let footerDivider = makeHairline()
    let footerLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var driverRows: [EraDriverRowView] = []
    private var driverRowsCache: [Int: [EraDriverRowView]] = [:]
    private let category: String

    init(title: String, category: String) {
        self.category = category
        self.heading = makeEyebrowLabel(title)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let headerRow = NSStackView(views: [heading, NSView(), countBadge])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        countBadge.isHidden = true

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = InsightType.system(12.5, .regular)
        emptyLabel.textColor = EraTone.secondaryInk
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        footerLabel.font = InsightType.digits(11.5, .medium)
        footerLabel.textColor = EraTone.mutedInk
        footerLabel.maximumNumberOfLines = 0
        footerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [headerRow, rowsStack, emptyLabel, footerDivider, footerLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: headerRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            emptyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(era: ListeningErasReport.Era, family: ListeningErasReport.DriverFamily?) {
        for view in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        driverRows = []

        if !era.isDetailed {
            countBadge.isHidden = true
            rowsStack.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "Drivers require the full eras.json report."
            footerDivider.isHidden = true
            footerLabel.isHidden = true
            footerLabel.stringValue = ""
            return
        }

        if era.isFirstInBlock && era.artists == nil && era.genres == nil {
            countBadge.isHidden = true
            rowsStack.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "First era in its coverage block; no prior era to compare."
            footerDivider.isHidden = true
            footerLabel.isHidden = true
            footerLabel.stringValue = ""
            return
        }

        guard let family else {
            countBadge.isHidden = true
            rowsStack.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "\(category) drivers not reported in this file."
            footerDivider.isHidden = true
            footerLabel.isHidden = true
            footerLabel.stringValue = ""
            return
        }

        let built: [EraDriverRowView]
        if let cached = driverRowsCache[era.index] {
            built = cached
        } else {
            let maxMag = max(family.maxAbsDeltaPP, 0.01)
            var rows: [EraDriverRowView] = []
            for row in family.rising {
                rows.append(EraDriverRowView(driver: row, isRising: true, maxMagnitude: maxMag))
            }
            for row in family.falling {
                rows.append(EraDriverRowView(driver: row, isRising: false, maxMagnitude: maxMag))
            }
            built = rows
            driverRowsCache[era.index] = rows
        }
        driverRows = built

        if built.isEmpty {
            countBadge.isHidden = true
            rowsStack.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "No \(category.lowercased()) changes above the materiality threshold reported."
        } else {
            var countParts: [String] = []
            if !family.rising.isEmpty { countParts.append("\(family.rising.count) rising") }
            if !family.falling.isEmpty { countParts.append("\(family.falling.count) falling") }
            countBadge.configure(
                text: countParts.joined(separator: " · "),
                textColor: EraTone.secondaryInk,
                backgroundColor: EraTone.tileFill,
                borderColor: EraTone.hairlineSoft,
                font: InsightType.digits(10.5, .medium)
            )
            countBadge.isHidden = false

            emptyLabel.isHidden = true
            rowsStack.isHidden = false
            for (index, rowView) in built.enumerated() {
                rowsStack.addArrangedSubview(rowView)
                rowView.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
                if index < built.count - 1 {
                    let sep = makeHairline(color: EraTone.hairlineSoft)
                    rowsStack.addArrangedSubview(sep)
                    sep.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
                }
            }
        }

        var footerParts: [String] = []
        if let unknown = family.unknownShareDeltaPP {
            footerParts.append("Unknown share change: \(ListeningErasPresentation.signedPoints(unknown))")
        }
        if let tested = family.candidatesTested, let significant = family.significantCount {
            footerParts.append("Candidates tested: \(tested) · q ≤ 0.1: \(significant)")
        } else if let tested = family.candidatesTested {
            footerParts.append("Candidates tested: \(tested)")
        }
        if let minDelta = family.minAbsoluteDeltaPP {
            footerParts.append("Threshold: ≥ \(ListeningErasPresentation.decimal(minDelta, places: 1)) pp")
        }
        if footerParts.isEmpty {
            footerDivider.isHidden = true
            footerLabel.isHidden = true
            footerLabel.stringValue = ""
        } else {
            footerDivider.isHidden = false
            footerLabel.isHidden = false
            footerLabel.stringValue = footerParts.joined(separator: "  ·  ")
        }
    }

}

// MARK: - Boundary Evidence & Uncertainty Card

final class EraMetricTileView: NSView, AppearanceRefreshable {
    let caption: String
    let valueLabel = NSTextField(labelWithString: "")
    let bar: EraProgressBarView

    init(caption: String, valueText: String, fraction: Double, barColor: NSColor) {
        self.caption = caption
        self.bar = EraProgressBarView(height: 5, fillColor: barColor, trackColor: EraTone.meterTrack)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 0.75
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        refreshAppearance()

        let captionLabel = makeEyebrowLabel(caption)
        valueLabel.stringValue = valueText
        valueLabel.font = InsightType.digits(18, .semibold)
        valueLabel.textColor = InsightPalette.graphite
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        bar.fraction = fraction
        bar.setAccessibilityLabel("\(caption), \(valueText)")

        let stack = NSStackView(views: [captionLabel, valueLabel, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(7, after: valueLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            captionLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        setAccessibilityLabel("\(caption), \(valueText)")
    }

    required init?(coder: NSCoder) { fatalError() }
    func refreshAppearance() {
        setLayerBackground(EraTone.tileFill)
        setLayerBorder(EraTone.hairlineSoft)
        valueLabel.textColor = InsightPalette.graphite
    }

}

private final class EraResponsiveGridView: NSView {
    private var items: [NSView] = []
    private var maxColumns: Int
    private var minColumnWidth: CGFloat
    private var hSpacing: CGFloat
    private var vSpacing: CGFloat
    private var cachedHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    init(maxColumns: Int, minColumnWidth: CGFloat, hSpacing: CGFloat = 10, vSpacing: CGFloat = 10) {
        self.maxColumns = maxColumns
        self.minColumnWidth = minColumnWidth
        self.hSpacing = hSpacing
        self.vSpacing = vSpacing
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ views: [NSView]) {
        if views.count == items.count, zip(views, items).allSatisfy({ $0 === $1 }) { return }
        for existing in items { existing.removeFromSuperview() }
        items = views
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        needsLayout = true
        if bounds.width > 0 { layoutItems(forWidth: bounds.width) }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: cachedHeight)
    }

    override func layout() {
        super.layout()
        if bounds.width > 0 {
            layoutItems(forWidth: bounds.width)
        }
    }

    private func layoutItems(forWidth width: CGFloat) {
        guard !items.isEmpty else {
            if cachedHeight != 0 {
                cachedHeight = 0
                invalidateIntrinsicContentSize()
            }
            return
        }
        let possibleCols = max(1, Int((width + hSpacing) / (minColumnWidth + hSpacing)))
        let cols: Int
        if possibleCols >= maxColumns {
            cols = maxColumns
        } else if possibleCols >= 2 {
            cols = 2
        } else {
            cols = 1
        }
        let effectiveCols = min(cols, items.count)
        let colW = max(60, (width - CGFloat(effectiveCols - 1) * hSpacing) / CGFloat(effectiveCols))
        let rows = (items.count + effectiveCols - 1) / effectiveCols

        var y: CGFloat = 0
        for row in 0..<rows {
            var rowH: CGFloat = 0
            for col in 0..<effectiveCols {
                let idx = row * effectiveCols + col
                guard idx < items.count else { continue }
                let item = items[idx]
                rowH = max(rowH, item.fittingSize.height)
            }
            for col in 0..<effectiveCols {
                let idx = row * effectiveCols + col
                guard idx < items.count else { continue }
                items[idx].frame = NSRect(x: CGFloat(col) * (colW + hSpacing), y: y, width: colW, height: rowH)
            }
            y += rowH + (row < rows - 1 ? vSpacing : 0)
        }

        if abs(y - cachedHeight) > 0.5 {
            cachedHeight = y
            invalidateIntrinsicContentSize()
        }
    }
}

final class EraIntervalRowView: NSView, AppearanceRefreshable {
    let nameLabel = NSTextField(labelWithString: "")
    let rangeLabel = NSTextField(labelWithString: "")
    let metricKey: String

    init(interval: ListeningErasReport.DisplayInterval) {
        self.metricKey = interval.key
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 0.75
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        refreshAppearance()

        nameLabel.stringValue = interval.label
        nameLabel.font = InsightType.system(11.5, .medium)
        nameLabel.textColor = EraTone.secondaryInk
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        rangeLabel.stringValue = ListeningErasPresentation.intervalRange(interval)
        rangeLabel.font = InsightType.digits(11.5, .semibold)
        rangeLabel.textColor = InsightPalette.graphite
        rangeLabel.alignment = .right
        rangeLabel.setContentHuggingPriority(.required, for: .horizontal)
        rangeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(nameLabel)
        addSubview(rangeLabel)
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            nameLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: rangeLabel.leadingAnchor, constant: -10),
            rangeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            rangeLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
    func refreshAppearance() {
        setLayerBackground(EraTone.tileFill)
        setLayerBorder(EraTone.hairlineSoft)
        nameLabel.textColor = EraTone.secondaryInk
        rangeLabel.textColor = InsightPalette.graphite
    }

}

final class EraBoundaryUncertaintyCardView: NSView, AppearanceRefreshable {
    private let card = EraCardView()
    private let boundaryHeading = makeEyebrowLabel("Boundary evidence")
    private let tilesGrid = EraResponsiveGridView(maxColumns: 4, minColumnWidth: 128, hSpacing: 10, vSpacing: 10)
    private let calloutBox = NSView()
    let calloutLabel = NSTextField(wrappingLabelWithString: "")
    private let sectionDivider = makeHairline()
    private let uncertaintyHeading = makeEyebrowLabel("Uncertainty & confidence basis")
    private let basisCaption = NSTextField(labelWithString: "Confidence basis")
    private let basisFlow = EraFlowView()
    private let intervalsCaption = NSTextField(labelWithString: "95% week-block bootstrap intervals")
    private let intervalsGrid = EraResponsiveGridView(maxColumns: 2, minColumnWidth: 230, hSpacing: 10, vSpacing: 8)
    let uncertaintyEmptyLabel = NSTextField(wrappingLabelWithString: "")

    private(set) var metricTiles: [EraMetricTileView] = []
    private(set) var basisChips: [EraPillView] = []
    private(set) var intervalRows: [EraIntervalRowView] = []
    private struct CachedEraContent {
        let tiles: [EraMetricTileView]
        let chips: [EraPillView]
        let rows: [EraIntervalRowView]
    }
    private var contentCache: [Int: CachedEraContent] = [:]

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        calloutBox.wantsLayer = true
        calloutBox.layer?.borderWidth = 0.75
        calloutBox.layer?.cornerRadius = 10
        calloutBox.layer?.cornerCurve = .continuous
        calloutBox.translatesAutoresizingMaskIntoConstraints = false
        calloutBox.setLayerBackground(EraTone.tileFill)
        calloutBox.setLayerBorder(EraTone.hairlineSoft)

        let infoIcon = NSImageView()
        infoIcon.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        infoIcon.contentTintColor = EraTone.mutedInk
        infoIcon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        infoIcon.translatesAutoresizingMaskIntoConstraints = false

        calloutLabel.font = InsightType.system(12, .regular)
        calloutLabel.textColor = EraTone.secondaryInk
        calloutLabel.maximumNumberOfLines = 0
        calloutLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        calloutLabel.translatesAutoresizingMaskIntoConstraints = false

        calloutBox.addSubview(infoIcon)
        calloutBox.addSubview(calloutLabel)
        NSLayoutConstraint.activate([
            infoIcon.leadingAnchor.constraint(equalTo: calloutBox.leadingAnchor, constant: 12),
            infoIcon.topAnchor.constraint(equalTo: calloutBox.topAnchor, constant: 11),
            infoIcon.widthAnchor.constraint(equalToConstant: 14),
            infoIcon.heightAnchor.constraint(equalToConstant: 14),
            calloutLabel.leadingAnchor.constraint(equalTo: infoIcon.trailingAnchor, constant: 8),
            calloutLabel.trailingAnchor.constraint(equalTo: calloutBox.trailingAnchor, constant: -12),
            calloutLabel.topAnchor.constraint(equalTo: calloutBox.topAnchor, constant: 10),
            calloutLabel.bottomAnchor.constraint(equalTo: calloutBox.bottomAnchor, constant: -10)
        ])

        basisCaption.font = InsightType.system(11.5, .medium)
        basisCaption.textColor = EraTone.mutedInk
        basisCaption.translatesAutoresizingMaskIntoConstraints = false

        basisFlow.horizontalSpacing = 6
        basisFlow.verticalSpacing = 6

        intervalsCaption.font = InsightType.system(11.5, .medium)
        intervalsCaption.textColor = EraTone.mutedInk
        intervalsCaption.translatesAutoresizingMaskIntoConstraints = false

        uncertaintyEmptyLabel.font = InsightType.system(12.5, .regular)
        uncertaintyEmptyLabel.textColor = EraTone.secondaryInk
        uncertaintyEmptyLabel.maximumNumberOfLines = 0
        uncertaintyEmptyLabel.stringValue = "No confidence basis or bootstrap intervals reported in this file."
        uncertaintyEmptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        uncertaintyEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            boundaryHeading,
            tilesGrid,
            calloutBox,
            sectionDivider,
            uncertaintyHeading,
            basisCaption,
            basisFlow,
            intervalsCaption,
            intervalsGrid,
            uncertaintyEmptyLabel
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: tilesGrid)
        stack.setCustomSpacing(16, after: calloutBox)
        stack.setCustomSpacing(14, after: sectionDivider)
        stack.setCustomSpacing(6, after: basisCaption)
        stack.setCustomSpacing(14, after: basisFlow)
        stack.setCustomSpacing(6, after: intervalsCaption)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),

            boundaryHeading.widthAnchor.constraint(equalTo: stack.widthAnchor),
            tilesGrid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            calloutBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sectionDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            uncertaintyHeading.widthAnchor.constraint(equalTo: stack.widthAnchor),
            basisFlow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            intervalsGrid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            uncertaintyEmptyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(era: ListeningErasReport.Era) {
        // Boundary evidence section
        let tiles: [EraMetricTileView]
        let chips: [EraPillView]
        let rows: [EraIntervalRowView]
        if let cached = contentCache[era.index] {
            tiles = cached.tiles
            chips = cached.chips
            rows = cached.rows
        } else {
            var builtTiles: [EraMetricTileView] = []
            if era.isDetailed && !era.isFirstInBlock, let boundary = era.boundary {
                if let artist = boundary.hellingerArtist {
                    builtTiles.append(EraMetricTileView(
                        caption: "Hellinger artist",
                        valueText: ListeningErasPresentation.decimal(artist, places: 4),
                        fraction: artist,
                        barColor: InsightPalette.violet
                    ))
                }
                if let genre = boundary.hellingerGenre {
                    builtTiles.append(EraMetricTileView(
                        caption: "Hellinger genre",
                        valueText: ListeningErasPresentation.decimal(genre, places: 4),
                        fraction: genre,
                        barColor: EraTone.genreBar
                    ))
                }
                if let exact = boundary.recoveryExact {
                    builtTiles.append(EraMetricTileView(
                        caption: "Exact recovery",
                        valueText: ListeningErasPresentation.percent(exact),
                        fraction: exact,
                        barColor: EraTone.tealBar
                    ))
                }
                if let near = boundary.recoveryNear {
                    builtTiles.append(EraMetricTileView(
                        caption: "Within 1 week",
                        valueText: ListeningErasPresentation.percent(near),
                        fraction: near,
                        barColor: EraTone.risingBar
                    ))
                }
            }
            tiles = builtTiles
            chips = era.confidenceReasons.map { reason -> EraPillView in
                let lower = reason.lowercased()
                let (text, bg, border, dot): (NSColor, NSColor, NSColor, NSColor?)
                if lower.hasSuffix("=yes") || lower.hasSuffix("=true") || lower.hasSuffix("=pass") {
                    (text, bg, border, dot) = (EraTone.risingText, EraTone.risingFill, EraTone.risingBorder, EraTone.risingBar)
                } else if lower.hasSuffix("=no") || lower.hasSuffix("=false") || lower.hasSuffix("=fail") {
                    (text, bg, border, dot) = (EraTone.lowText, EraTone.lowFill, EraTone.lowBorder, EraTone.lowStripe)
                } else {
                    (text, bg, border, dot) = (EraTone.secondaryInk, EraTone.tileFill, EraTone.hairlineSoft, nil)
                }
                return EraPillView(
                    text: reason,
                    textColor: text,
                    backgroundColor: bg,
                    borderColor: border,
                    dotColor: dot,
                    font: InsightType.digits(11, .medium),
                    horizontalInset: 9,
                    verticalInset: 3.5
                )
            }
            rows = ListeningErasReport.orderedIntervals(for: era).map { EraIntervalRowView(interval: $0) }
            contentCache[era.index] = CachedEraContent(tiles: tiles, chips: chips, rows: rows)
        }
        metricTiles = tiles
        tilesGrid.setItems(tiles)
        if tiles.isEmpty {
            tilesGrid.isHidden = true
            calloutBox.isHidden = false
            calloutLabel.stringValue = ListeningErasPresentation.boundary(for: era)
        } else {
            tilesGrid.isHidden = false
            calloutBox.isHidden = true
            if !calloutLabel.stringValue.isEmpty { calloutLabel.stringValue = "" }
        }

        basisChips = chips
        basisFlow.setItems(chips)
        let hasBasis = !chips.isEmpty
        basisCaption.isHidden = !hasBasis
        basisFlow.isHidden = !hasBasis

        // Bootstrap intervals
        intervalRows = rows
        intervalsGrid.setItems(rows)
        let hasIntervals = !rows.isEmpty
        intervalsCaption.isHidden = !hasIntervals
        intervalsGrid.isHidden = !hasIntervals

        uncertaintyEmptyLabel.isHidden = hasBasis || hasIntervals
    }
    func refreshAppearance() {
        calloutBox.setLayerBackground(EraTone.tileFill)
        calloutBox.setLayerBorder(EraTone.hairlineSoft)
    }

}

// MARK: - Representative Tracks Card

final class EraTrackRowView: NSView {
    let referenceLabel = NSTextField(labelWithString: "")
    let artistLabel = NSTextField(labelWithString: "")
    let statsLabel = NSTextField(labelWithString: "")

    init(index: Int, track: ListeningErasReport.Track) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let rankLabel = NSTextField(labelWithString: "\(index + 1)")
        rankLabel.font = InsightType.digits(11.5, .medium)
        rankLabel.textColor = EraTone.mutedInk
        rankLabel.alignment = .right
        rankLabel.translatesAutoresizingMaskIntoConstraints = false

        referenceLabel.stringValue = track.reference
        referenceLabel.toolTip = track.reference
        referenceLabel.font = InsightType.system(12.5, .semibold)
        referenceLabel.textColor = InsightPalette.graphite
        referenceLabel.lineBreakMode = .byTruncatingMiddle
        referenceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        referenceLabel.translatesAutoresizingMaskIntoConstraints = false

        artistLabel.stringValue = track.linkedArtist ?? ""
        artistLabel.toolTip = track.linkedArtist
        artistLabel.font = InsightType.system(11.5, .regular)
        artistLabel.textColor = EraTone.secondaryInk
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.isHidden = track.linkedArtist == nil
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        artistLabel.translatesAutoresizingMaskIntoConstraints = false

        var metaParts: [String] = []
        if let plays = track.plays { metaParts.append("\(ListeningErasPresentation.groupedInteger(plays)) plays") }
        if let duration = track.durationMs {
            metaParts.append(FormatSupport.formatDuration(milliseconds: duration))
        }
        statsLabel.stringValue = metaParts.joined(separator: " · ")
        statsLabel.font = InsightType.digits(11.5, .medium)
        statsLabel.textColor = EraTone.secondaryInk
        statsLabel.alignment = .right
        statsLabel.setContentHuggingPriority(.required, for: .horizontal)
        statsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statsLabel.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: artistLabel.isHidden ? [referenceLabel] : [referenceLabel, artistLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(rankLabel)
        addSubview(textStack)
        addSubview(statsLabel)

        var constraints: [NSLayoutConstraint] = [
            rankLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            rankLabel.widthAnchor.constraint(equalToConstant: 20),
            rankLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 10),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: statsLabel.leadingAnchor, constant: -12),
            referenceLabel.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),

            statsLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            statsLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ]
        if !artistLabel.isHidden {
            constraints.append(artistLabel.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class EraTracksCardView: NSView {
    private let card = EraCardView()
    private let heading = makeEyebrowLabel("Representative tracks")
    private let rowsStack = NSStackView()
    let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var trackRows: [EraTrackRowView] = []
    private var trackRowsCache: [Int: [EraTrackRowView]] = [:]

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = InsightType.system(12.5, .regular)
        emptyLabel.textColor = EraTone.secondaryInk
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [heading, rowsStack, emptyLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

            heading.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            emptyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(era: ListeningErasReport.Era) {
        for view in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        trackRows = []

        if !era.isDetailed || era.tracks.isEmpty {
            rowsStack.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.stringValue = ListeningErasPresentation.tracks(for: era)
            return
        }

        emptyLabel.isHidden = true
        rowsStack.isHidden = false
        let built: [EraTrackRowView]
        if let cached = trackRowsCache[era.index] {
            built = cached
        } else {
            var rows: [EraTrackRowView] = []
            for (index, track) in era.tracks.enumerated() {
                rows.append(EraTrackRowView(index: index, track: track))
            }
            built = rows
            trackRowsCache[era.index] = rows
        }
        for (index, row) in built.enumerated() {
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            if index < built.count - 1 {
                let sep = makeHairline(color: EraTone.hairlineSoft)
                rowsStack.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            }
        }
        trackRows = built
    }

}

// MARK: - Era detail container

final class EraDetailView: NSView, AppearanceRefreshable {
    let heroCard = EraHeroCardView()
    let attributionCard = EraAttributionCardView()
    let artistDriversCard = EraDriversCardView(title: "Artist drivers vs prior era", category: "Artist")
    let genreDriversCard = EraDriversCardView(title: "Genre drivers vs prior era", category: "Genre")
    let boundaryCard = EraBoundaryUncertaintyCardView()
    let tracksCard = EraTracksCardView()
    let exploratoryLabel = NSTextField(wrappingLabelWithString: "")
    private let noteBox = NSView()

    var titleLabel: NSTextField { heroCard.titleLabel }
    var confidenceLabel: EraPillView { heroCard.confidenceLabel }
    var spanLabel: NSTextField { heroCard.spanLabel }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        noteBox.wantsLayer = true
        noteBox.layer?.borderWidth = 0.75
        noteBox.layer?.cornerRadius = 11
        noteBox.layer?.cornerCurve = .continuous
        noteBox.translatesAutoresizingMaskIntoConstraints = false
        noteBox.setLayerBackground(EraTone.tileFill)
        noteBox.setLayerBorder(EraTone.hairlineSoft)

        let noteIcon = NSImageView()
        noteIcon.image = NSImage(systemSymbolName: "sparkles.rectangle.stack", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        noteIcon.contentTintColor = EraTone.mutedInk
        noteIcon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        noteIcon.translatesAutoresizingMaskIntoConstraints = false

        exploratoryLabel.font = InsightType.system(11.5, .regular)
        exploratoryLabel.textColor = EraTone.secondaryInk
        exploratoryLabel.maximumNumberOfLines = 0
        exploratoryLabel.lineBreakMode = .byWordWrapping
        exploratoryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        exploratoryLabel.stringValue = "Exploratory segmentation · boundaries depend on analysis settings and sampling; treat periods as descriptive hypotheses about recorded exposure, not causes or preferences."
        exploratoryLabel.translatesAutoresizingMaskIntoConstraints = false

        noteBox.addSubview(noteIcon)
        noteBox.addSubview(exploratoryLabel)
        NSLayoutConstraint.activate([
            noteIcon.leadingAnchor.constraint(equalTo: noteBox.leadingAnchor, constant: 14),
            noteIcon.topAnchor.constraint(equalTo: noteBox.topAnchor, constant: 12),
            noteIcon.widthAnchor.constraint(equalToConstant: 14),
            noteIcon.heightAnchor.constraint(equalToConstant: 14),
            exploratoryLabel.leadingAnchor.constraint(equalTo: noteIcon.trailingAnchor, constant: 9),
            exploratoryLabel.trailingAnchor.constraint(equalTo: noteBox.trailingAnchor, constant: -14),
            exploratoryLabel.topAnchor.constraint(equalTo: noteBox.topAnchor, constant: 11),
            exploratoryLabel.bottomAnchor.constraint(equalTo: noteBox.bottomAnchor, constant: -11)
        ])

        let stack = NSStackView(views: [
            heroCard,
            attributionCard,
            artistDriversCard,
            genreDriversCard,
            boundaryCard,
            tracksCard,
            noteBox
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(era: ListeningErasReport.Era) {
        heroCard.update(era: era)
        attributionCard.update(era: era)
        artistDriversCard.update(era: era, family: era.artists)
        genreDriversCard.update(era: era, family: era.genres)
        boundaryCard.update(era: era)
        tracksCard.update(era: era)
    }
    func refreshAppearance() {
        noteBox.setLayerBackground(EraTone.tileFill)
        noteBox.setLayerBorder(EraTone.hairlineSoft)
    }

}

// MARK: - Listening eras surface

final class ListeningErasView: NSView, AppearanceRefreshable {
    let report: ListeningErasReport
    let scrollView = NSScrollView()
    let document = FlippedView()
    let timeline: EraTimelineView
    let detailView = EraDetailView()
    let coverageRow = EraCoveragePillRow()
    let emptyStateCard = InsightSurfaceView()
    let emptyTitleLabel = NSTextField(labelWithString: "No modeled listening eras")
    let emptyDetailLabel = NSTextField(wrappingLabelWithString: "")

    var onSelectEra: ((ListeningErasReport.Era) -> Void)?
    private(set) var selectedIndex: Int?
    private(set) var lastTransitionAnimated = false
    private var detailContainer: NSView?
    private var timelineCard: EraCardView?
    private var detailCard: NSView?
    private let emptyIconWell = NSView()
    private var reduceMotionOverride: Bool?
    private let detailSettler = MotionSettler()

    static let transitionSeconds: TimeInterval = Motion.quick

    static func transitionDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : transitionSeconds
    }

    var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init(report: ListeningErasReport) {
        self.report = report
        self.timeline = EraTimelineView(report: report)
        super.init(frame: .zero)
        wantsLayer = true
        setLayerBackground(InsightPalette.ivory)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening eras")
        build()
        timeline.onSelect = { [weak self] index in
            self?.selectEra(at: index, animated: true, notify: true)
        }
        if !report.eras.isEmpty {
            selectEra(at: report.eras.count - 1, animated: false, notify: false)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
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

        let title = NSTextField(labelWithString: "Listening eras")
        title.font = InsightType.system(29, .bold)
        title.textColor = InsightPalette.graphite
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(wrappingLabelWithString: "Exploratory time segments inferred from changing artist composition. Select an era on the timeline or use the arrow keys to inspect its exposure, drivers, boundary evidence and uncertainty.")
        subtitle.font = InsightType.system(13, .regular)
        subtitle.textColor = EraTone.secondaryInk
        subtitle.maximumNumberOfLines = 0
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView(views: [title, subtitle])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false
        subtitle.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true

        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(header)

        if report.eras.isEmpty {
            buildEmptyState()
            contentStack.addArrangedSubview(emptyStateCard)
        } else {
            buildTimelineCard()
            buildDetailSection()
            if let timelineCard { contentStack.addArrangedSubview(timelineCard) }
            if let detailCard { contentStack.addArrangedSubview(detailCard) }
        }

        for view in contentStack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        document.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28),
            contentStack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: 28),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 1020)
        ])
        let fill = contentStack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
        fill.priority = .defaultHigh
        fill.isActive = true
    }

    private func buildEmptyState() {
        emptyStateCard.cornerRadius = 18
        emptyStateCard.fillColor = InsightPalette.surface
        emptyStateCard.borderColor = EraTone.hairline
        emptyStateCard.borderWidth = 0.75
        emptyStateCard.shadowOpacity = 0.032
        emptyStateCard.translatesAutoresizingMaskIntoConstraints = false

        let iconWell = emptyIconWell
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = 12
        iconWell.layer?.cornerCurve = .continuous
        iconWell.setLayerBackground(InsightPalette.violetSoft)
        iconWell.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "timeline.selection", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: nil)
        icon.contentTintColor = InsightPalette.violetDeep
        icon.symbolConfiguration = .init(pointSize: 20, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(icon)

        emptyTitleLabel.font = InsightType.system(18, .semibold)
        emptyTitleLabel.textColor = InsightPalette.graphite
        emptyTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        emptyDetailLabel.font = InsightType.system(13, .regular)
        emptyDetailLabel.textColor = EraTone.secondaryInk
        emptyDetailLabel.maximumNumberOfLines = 0
        emptyDetailLabel.stringValue = "Generate a matching eras.json beside dashboard.json with the local eras analysis, then reopen the app. This view never invents periods or fills gaps with synthetic data."
        emptyDetailLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [iconWell, emptyTitleLabel, emptyDetailLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateCard.addSubview(stack)
        NSLayoutConstraint.activate([
            iconWell.widthAnchor.constraint(equalToConstant: 44),
            iconWell.heightAnchor.constraint(equalToConstant: 44),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            stack.leadingAnchor.constraint(equalTo: emptyStateCard.leadingAnchor, constant: 26),
            stack.trailingAnchor.constraint(equalTo: emptyStateCard.trailingAnchor, constant: -26),
            stack.topAnchor.constraint(equalTo: emptyStateCard.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: emptyStateCard.bottomAnchor, constant: -24),
            emptyDetailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func buildTimelineCard() {
        let card = EraCardView()

        let caption = makeEyebrowLabel("Timeline · select an era")
        let keyHint = EraPillView(
            text: "← → keys to step",
            textColor: EraTone.mutedInk,
            backgroundColor: EraTone.tileFill,
            borderColor: EraTone.hairlineSoft,
            font: InsightType.system(10, .medium),
            horizontalInset: 8,
            verticalInset: 2.5
        )
        let headerRow = NSStackView(views: [caption, NSView(), keyHint])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        timeline.translatesAutoresizingMaskIntoConstraints = false
        let divider = makeHairline(color: EraTone.hairlineSoft)
        coverageRow.update(report: report)

        let stack = NSStackView(views: [headerRow, timeline, divider, coverageRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(8, after: timeline)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),

            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            timeline.widthAnchor.constraint(equalTo: stack.widthAnchor),
            timeline.heightAnchor.constraint(equalToConstant: EraTimelineView.preferredHeight),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            coverageRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        timelineCard = card
    }

    private func buildDetailSection() {
        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false

        let heading = makeEyebrowLabel("Selected era")
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(detailView)

        wrapper.addSubview(heading)
        wrapper.addSubview(container)
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 4),
            heading.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -4),
            heading.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 4),

            container.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            container.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            container.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),

            detailView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            detailView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            detailView.topAnchor.constraint(equalTo: container.topAnchor),
            detailView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        detailContainer = container
        detailCard = wrapper
    }

    func selectEra(at index: Int, animated: Bool = true, notify: Bool = true) {
        guard report.eras.indices.contains(index) else { return }
        let changed = selectedIndex != index
        selectedIndex = index
        timeline.selectedIndex = index
        let era = report.eras[index]
        detailView.update(era: era)
        let shouldAnimate = animated && !reduceMotion && changeDuration(for: changed) > 0
        lastTransitionAnimated = shouldAnimate
        guard let detailContainer else { return }
        if shouldAnimate {
            let duration = Self.transitionDuration(reduceMotion: false)
            detailSettler.animate(
                duration: duration,
                curve: .enter,
                changes: {
                    detailContainer.alphaValue = 1
                    Motion.pulse(detailContainer, from: 0.72, duration: duration, curve: .enter)
                },
                settle: {
                    Motion.settle(detailContainer)
                }
            )
        } else {
            detailSettler.settle()
            detailContainer.layer?.removeAllAnimations()
            detailContainer.alphaValue = 1
        }
        if changed && notify {
            onSelectEra?(era)
        }
    }

    private func changeDuration(for changed: Bool) -> TimeInterval {
        changed ? Self.transitionDuration(reduceMotion: reduceMotion) : 0
    }

    /// Test hook: production follows the system Reduce Motion setting.
    func setReduceMotionOverride(_ value: Bool?) {
        reduceMotionOverride = value
    }

    @discardableResult
    func stepSelection(by delta: Int) -> Bool {
        guard !report.eras.isEmpty else { return false }
        let current = selectedIndex ?? (delta > 0 ? -1 : report.eras.count)
        let next = min(max(current + delta, 0), report.eras.count - 1)
        guard next != selectedIndex else { return false }
        selectEra(at: next, animated: true, notify: true)
        return true
    }
}

extension ListeningErasView {
    func refreshAppearance() {
        setLayerBackground(InsightPalette.ivory)
        emptyIconWell.setLayerBackground(InsightPalette.violetSoft)
        emptyTitleLabel.textColor = InsightPalette.graphite
        emptyDetailLabel.textColor = EraTone.secondaryInk
        needsDisplay = true
    }
}
