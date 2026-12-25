import AppKit
import QuartzCore

/// Top-level sections in the sidebar and legacy saved-route compatibility.
/// Raw IDs 0..10 are preserved so existing saved sessions remain valid.
enum HistorySection: Int, CaseIterable, Sendable {
    case overview = 0
    case years = 1
    case eras = 2
    case insights = 3
    case replay = 4
    case statistics = 5
    case discovery = 6
    case library = 7
    case songs = 8
    case artists = 9
    case albums = 10

    struct SidebarGroup: Equatable, Sendable {
        let title: String?
        let sections: [HistorySection]
    }

    /// Single ordered destination list shared by the sidebar and Go menu.
    static let sidebarGroups: [SidebarGroup] = [
        SidebarGroup(title: "History", sections: [.overview, .years, .eras]),
        SidebarGroup(title: "Library", sections: [.songs, .artists, .albums, .library]),
        SidebarGroup(title: "Explore", sections: [.discovery, .insights, .replay])
    ]

    static let sidebarOrder: [HistorySection] = sidebarGroups.flatMap(\.sections)

    static let allCases: [HistorySection] = [
        .overview, .years, .eras, .insights, .replay, .statistics, .songs, .discovery, .library, .artists, .albums
    ]

    /// Routes not shown directly in the sidebar highlight their parent destination.
    var sidebarParent: HistorySection {
        switch self {
        case .statistics: return .insights
        default: return self
        }
    }

    var isSecondary: Bool { self == .statistics }

    /// Unavailable destinations kept visible as dimmed WIP entries for now
    /// while their views are still in development.
    var isWorkInProgress: Bool {
        switch self {
        case .eras, .discovery, .insights, .replay, .statistics: return true
        case .overview, .years, .songs, .artists, .albums, .library: return false
        }
    }

    var isDashboard: Bool { self == .overview || self == .years }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .years: return "Calendar"
        case .eras: return "Timeline"
        case .insights: return "Insights"
        case .replay: return "Replay"
        case .statistics: return "Statistics"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .songs: return "Songs"
        case .discovery: return "Discovery"
        case .library: return "Playlists"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .years: return "calendar"
        case .eras: return "clock.arrow.circlepath"
        case .insights: return "sparkles"
        case .replay: return "play.circle"
        case .statistics: return "chart.bar"
        case .artists: return "music.mic"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        case .discovery: return "sparkle.magnifyingglass"
        case .library: return "music.note.list"
        }
    }

    var toolTipText: String {
        switch self {
        case .overview: return "Summary of recorded listening time"
        case .years: return "Browse listening history by year, month and day"
        case .eras: return "Explore detected listening eras on a timeline"
        case .insights: return "Explore listening patterns, eras and statistics"
        case .replay: return "Step through listening history as a visual story"
        case .statistics: return "Historical plays, skips and ranked artists and songs"
        case .artists: return "Browse every credited artist across all recorded history"
        case .albums: return "Browse observed albums by title and credited artist"
        case .songs: return "Search every song and inspect monthly plays, skips and listening patterns"
        case .discovery: return "Find similar songs from session co-listening history"
        case .library: return "Playlists, saved library additions, favorites and listening overlap"
        }
    }
}

/// Compact editorial preview tiles for calendar Years and Listening eras.
final class PeriodTile: NSButton {
    private var bars = [Int64](repeating: 0, count: 18)
    private let heading: String
    private let caption: String
    private var totals: [Int: Int64] = [:]
    private var recorded: Int64 = 0
    private let detail: String
    var selected = false { didSet { if oldValue != selected { needsDisplay = true } } }

    init(period: ListeningPeriod, store: DashboardStore) {
        let first = CivilDate.fromDayNumber(period.days.lowerBound)
        let last = CivilDate.fromDayNumber(period.days.upperBound)
        func month(_ d: CivilDate) -> String {
            "\(CivilDate.monthNames[d.month - 1]) ’\(String(d.year).suffix(2))"
        }
        caption = period.kind == .era ? "\(month(first)) – \(month(last))" : period.note
        heading = period.title
        let periodEntries = store.entries(inDays: period.days)
        for entry in periodEntries {
            let day = store.endDayNumber - entry.daysAgo
            recorded += entry.milliseconds
            bars[(day - period.days.lowerBound) * 18 / period.days.count] += entry.milliseconds
            if !store.artistIsUnknown[entry.artistIndex] {
                totals[entry.artistIndex, default: 0] += entry.milliseconds
            }
        }
        let counts = totals
        let leader = counts.keys.sorted {
            counts[$0] == counts[$1] ? $0 < $1 : counts[$0]! > counts[$1]!
        }.first
        detail = leader.map { store.artistNames[$0] } ?? "Unassigned"
        super.init(frame: .zero)
        isBordered = false
        title = heading
        toolTip = "\(period.span)\n\(period.note)\nTop artist   \(detail)\n\(FormatSupport.formatDuration(milliseconds: bars.reduce(0, +))) recorded"
        setAccessibilityLabel("\(heading), \(period.span), top artist \(detail)")
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func biggestGain(over earlier: PeriodTile, store: DashboardStore) -> String? {
        guard earlier.recorded > 0, recorded > 0 else { return nil }
        var best: (name: String, gain: Double)?
        for i in totals.keys.sorted() {
            let gain = Double(totals[i]!) / Double(recorded)
                - Double(earlier.totals[i, default: 0]) / Double(earlier.recorded)
            if gain > (best?.gain ?? 0.0005) { best = (store.artistNames[i], gain) }
        }
        guard let best else { return nil }
        return "\(best.name) gained the most since \(earlier.heading), up \(String(format: "%.1f", best.gain * 100)) percentage points of recorded time."
    }

    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 80, height: 100) }

    func refreshAppearance() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
        (selected ? Theme.raspberry : isHighlighted ? Theme.surfaceHover : Theme.surfaceSubtle.withAlphaComponent(0.7)).setFill()
        shape.fill()
        if selected {
            Theme.raspberryDeep.setStroke()
            shape.lineWidth = 0.75
            shape.stroke()
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func text(_ value: String, _ y: CGFloat, _ size: CGFloat, _ color: NSColor) {
            (value as NSString).draw(
                in: NSRect(
                    x: 12,
                    y: isFlipped ? y : bounds.height - y - 18,
                    width: max(1, bounds.width - 24),
                    height: 18
                ),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: size > 12 ? .semibold : .regular),
                    .foregroundColor: selected ? NSColor.white : color,
                    .paragraphStyle: style
                ]
            )
        }
        text(heading, 9, 13.5, Theme.textPrimary)
        text(caption, 27, 11, Theme.textSecondary)
        text(detail, 45, 11.5, Theme.textPrimary)
        let peak = Double(max(bars.max() ?? 0, 1))
        let step = (bounds.width - 24) / CGFloat(bars.count)
        for (index, ms) in bars.enumerated() {
            let height = max(2, 22 * sqrt(Double(ms) / peak))
            let bar = NSRect(
                x: 12 + CGFloat(index) * step,
                y: isFlipped ? bounds.height - 11 - height : 11,
                width: max(1, step - 1.5),
                height: height
            )
            (selected ? NSColor.white : Theme.raspberry).withAlphaComponent(ms == 0 ? 0.16 : 0.78).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

/// Borderless native sidebar destination button supporting expanded and icon-only states.
final class SidebarItemButton: NSButton {
    let section: HistorySection
    private let iconView = NSImageView()
    private let captionLabel = NSTextField(labelWithString: "")
    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    var isSelectedItem = false {
        didSet { updateAppearance() }
    }

    var isCollapsed = false {
        didSet { updateLayoutMode() }
    }

    private var iconLeadingConstraint: NSLayoutConstraint?
    private var iconCenterXConstraint: NSLayoutConstraint?
    private var captionLeadingConstraint: NSLayoutConstraint?
    private var captionTrailingConstraint: NSLayoutConstraint?

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    init(section: HistorySection) {
        self.section = section
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        title = ""
        focusRingType = .exterior
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityLabel(section.title)
        toolTip = section.toolTipText
        if section.isWorkInProgress {
            toolTip = "\(section.title) — WIP"
            setAccessibilityLabel("\(section.title), work in progress")
            setAccessibilityValue("Work in progress")
            setAccessibilityEnabled(false)
        }

        let symbol = NSImage(systemSymbolName: section.symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
        symbol?.isTemplate = true
        iconView.image = symbol
        iconView.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        captionLabel.stringValue = section.title
        captionLabel.font = FontSupport.system(size: 13, weight: .medium)
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        captionLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(captionLabel)

        let iconLeading = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        let iconCenterX = iconView.centerXAnchor.constraint(equalTo: centerXAnchor)
        iconCenterX.isActive = false
        iconLeadingConstraint = iconLeading
        iconCenterXConstraint = iconCenterX
        let captionLeading = captionLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9)
        let captionTrailing = captionLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        captionLeadingConstraint = captionLeading
        captionTrailingConstraint = captionTrailing

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),

            iconLeading,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            captionLeading,
            captionTrailing,
            captionLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateLayoutMode() {
        captionLabel.isHidden = isCollapsed
        captionLeadingConstraint?.isActive = !isCollapsed
        captionTrailingConstraint?.isActive = !isCollapsed
        iconLeadingConstraint?.isActive = !isCollapsed
        iconCenterXConstraint?.isActive = isCollapsed
        if section.isWorkInProgress {
            toolTip = "\(section.title) — WIP"
        } else {
            toolTip = isCollapsed ? section.title : section.toolTipText
        }
    }

    func refreshAppearance() {
        updateAppearance()
    }

    private func updateAppearance() {
        if section.isWorkInProgress {
            applyBackground(NSColor.clear)
            layer?.borderColor = nil
            layer?.borderWidth = 0
            let muted = Theme.textTertiary.withAlphaComponent(0.42)
            iconView.contentTintColor = muted
            captionLabel.textColor = muted
            captionLabel.font = FontSupport.system(size: 13, weight: .regular)
            setAccessibilitySelected(false)
            return
        }
        if !isEnabled {
            applyBackground(NSColor.clear)
            layer?.borderColor = nil
            layer?.borderWidth = 0
            iconView.contentTintColor = Theme.textTertiary
            captionLabel.textColor = Theme.textTertiary
            captionLabel.font = FontSupport.system(size: 13, weight: .regular)
            setAccessibilitySelected(false)
            return
        }
        setAccessibilitySelected(isSelectedItem)
        layer?.borderColor = nil
        layer?.borderWidth = 0
        if isSelectedItem {
            let background = isPressed
                ? Theme.raspberry.withAlphaComponent(0.22)
                : Theme.sidebarGlassSelected
            applyBackground(background)
            iconView.contentTintColor = Theme.raspberryDeep
            captionLabel.textColor = Theme.raspberryDeep
            captionLabel.font = FontSupport.system(size: 13, weight: .semibold)
        } else if isHovered || isPressed {
            let background = isPressed
                ? Theme.sidebarHover
                : Theme.sidebarGlassHover
            applyBackground(background)
            iconView.contentTintColor = Theme.textPrimary.withAlphaComponent(0.9)
            captionLabel.textColor = Theme.textPrimary
            captionLabel.font = FontSupport.system(size: 13, weight: .medium)
        } else {
            applyBackground(NSColor.clear)
            iconView.contentTintColor = Theme.textSecondary
            captionLabel.textColor = Theme.textPrimary.withAlphaComponent(0.88)
            captionLabel.font = FontSupport.system(size: 13, weight: .medium)
        }
    }

    private func applyBackground(_ color: NSColor) {
        guard let layer else { return }
        let target = effectiveAppearance.resolvedCGColor(color)
        guard window?.isVisible == true, !Motion.systemReduceMotion else {
            layer.removeAnimation(forKey: "motion.sidebarBackground")
            layer.backgroundColor = target
            return
        }
        let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor ?? NSColor.clear.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = target
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = from
        animation.toValue = target
        animation.duration = Motion.micro
        animation.timingFunction = Motion.timingFunction(.enter)
        layer.removeAnimation(forKey: "motion.sidebarBackground")
        layer.add(animation, forKey: "motion.sidebarBackground")
        CATransaction.commit()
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
        guard isEnabled, !section.isWorkInProgress else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard !section.isWorkInProgress else { return }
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
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill()
    }

    override func resetCursorRects() {
        if isEnabled && !section.isWorkInProgress {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}

/// Borderless sidebar footer action button with hover feedback and no enclosing capsule.
final class SidebarFooterButton: NSButton {
    private let iconView = NSImageView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let showsTitle: Bool
    private let labelText: String
    private let defaultToolTip: String
    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?
    private var iconLeadingConstraint: NSLayoutConstraint?
    private var iconCenterXConstraint: NSLayoutConstraint?
    private var captionLeadingConstraint: NSLayoutConstraint?
    private var captionTrailingConstraint: NSLayoutConstraint?

    var isCollapsed = false {
        didSet { updateLayoutMode() }
    }

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    init(title: String, symbolName: String, accessibilityLabel: String, toolTipText: String, showsTitle: Bool) {
        self.showsTitle = showsTitle
        self.labelText = title
        self.defaultToolTip = toolTipText
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        self.title = ""
        focusRingType = .exterior
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityLabel)
        toolTip = toolTipText

        let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        icon?.isTemplate = true
        iconView.image = icon
        iconView.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        captionLabel.stringValue = title
        captionLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(captionLabel)

        let iconLeading = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        let iconCenter = iconView.centerXAnchor.constraint(equalTo: centerXAnchor)
        let captionLeading = captionLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8)
        let captionTrailing = captionLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6)
        iconLeadingConstraint = iconLeading
        iconCenterXConstraint = iconCenter
        captionLeadingConstraint = captionLeading
        captionTrailingConstraint = captionTrailing

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 17),
            iconView.heightAnchor.constraint(equalToConstant: 17),
            captionLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateLayoutMode()
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateLayoutMode() {
        let showCaption = showsTitle && !isCollapsed
        captionLabel.isHidden = !showCaption
        captionLeadingConstraint?.isActive = showCaption
        captionTrailingConstraint?.isActive = showCaption
        iconLeadingConstraint?.isActive = showCaption
        iconCenterXConstraint?.isActive = !showCaption
        toolTip = isCollapsed ? labelText : defaultToolTip
    }

    func refreshAppearance() {
        updateAppearance()
    }

    private func updateAppearance() {
        if !isEnabled {
            applyBackground(.clear)
            iconView.contentTintColor = Theme.textTertiary
            captionLabel.textColor = Theme.textTertiary
            return
        }
        if isHovered || isPressed {
            let color = isPressed ? Theme.sidebarHover : Theme.sidebarGlassHover
            applyBackground(color)
            iconView.contentTintColor = Theme.textPrimary.withAlphaComponent(0.9)
            captionLabel.textColor = Theme.textPrimary
        } else {
            applyBackground(.clear)
            iconView.contentTintColor = Theme.textSecondary
            captionLabel.textColor = Theme.textPrimary.withAlphaComponent(0.74)
        }
    }

    private func applyBackground(_ color: NSColor) {
        guard let layer else { return }
        let target = effectiveAppearance.resolvedCGColor(color)
        guard window?.isVisible == true, !Motion.systemReduceMotion else {
            layer.removeAnimation(forKey: "motion.sidebarFooterBackground")
            layer.backgroundColor = target
            return
        }
        let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor ?? NSColor.clear.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = target
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = from
        animation.toValue = target
        animation.duration = Motion.micro
        animation.timingFunction = Motion.timingFunction(.enter)
        layer.removeAnimation(forKey: "motion.sidebarFooterBackground")
        layer.add(animation, forKey: "motion.sidebarFooterBackground")
        CATransaction.commit()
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
        guard isEnabled else { return }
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
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill()
    }

    override func resetCursorRects() {
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }
}

/// Pure summary data for the quiet archive count block pinned above Settings.
struct SidebarArchiveSummary: Equatable, Sendable {
    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSize = 3
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()

    let totalMilliseconds: Int64
    let uniqueArtists: Int
    var uniqueSongs: Int?

    var totalHours: Int {
        Int((Double(totalMilliseconds) / 3_600_000.0).rounded())
    }

    var lines: [(value: String, unit: String)] {
        var result: [(value: String, unit: String)] = [
            (Self.format(totalHours), totalHours == 1 ? "hour" : "hours"),
            (Self.format(uniqueArtists), uniqueArtists == 1 ? "artist" : "artists")
        ]
        if let uniqueSongs, uniqueSongs > 0 {
            result.append((Self.format(uniqueSongs), uniqueSongs == 1 ? "song" : "songs"))
        }
        return result
    }

    var accessibleSummary: String {
        lines.map { "\($0.value) \($0.unit)" }.joined(separator: ", ")
    }

    private static func format(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func build(from store: DashboardStore, uniqueSongs: Int? = nil) -> SidebarArchiveSummary? {
        var total: Int64 = 0
        var artistIndices = Set<Int>()
        for entry in store.entries where entry.daysAgo >= 0 && entry.milliseconds > 0 {
            total += entry.milliseconds
            if !store.artistIsUnknown[entry.artistIndex] {
                artistIndices.insert(entry.artistIndex)
            }
        }
        guard total > 0 else { return nil }
        return SidebarArchiveSummary(
            totalMilliseconds: total,
            uniqueArtists: artistIndices.count,
            uniqueSongs: uniqueSongs
        )
    }
}

/// Clickable, quiet listening-history counts pinned above the sidebar footer.
final class SidebarArchiveSummaryButton: NSButton {
    private(set) var summary: SidebarArchiveSummary
    private var heightConstraint: NSLayoutConstraint?
    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    init(summary: SidebarArchiveSummary) {
        self.summary = summary
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        title = ""
        focusRingType = .exterior
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityHelp("View All Time overview")
        heightConstraint = heightAnchor.constraint(equalToConstant: Self.height(for: summary))
        heightConstraint?.isActive = true
        syncAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func update(summary: SidebarArchiveSummary) {
        guard summary != self.summary else { return }
        self.summary = summary
        heightConstraint?.constant = Self.height(for: summary)
        syncAccessibility()
        needsDisplay = true
    }

    func refreshAppearance() {
        needsDisplay = true
    }

    private static let verticalPadding: CGFloat = 8
    private static let lineHeight: CGFloat = 15
    private static let lineSpacing: CGFloat = 2

    private static func height(for summary: SidebarArchiveSummary) -> CGFloat {
        let count = CGFloat(summary.lines.count)
        return verticalPadding * 2 + count * lineHeight + max(0, count - 1) * lineSpacing
    }

    private func syncAccessibility() {
        setAccessibilityLabel(summary.accessibleSummary)
        toolTip = "\(summary.accessibleSummary)\nView All Time overview"
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        if isPressed {
            Theme.sidebarHover.setFill()
            shape.fill()
        } else if isHovered {
            Theme.sidebarGlassHover.setFill()
            shape.fill()
        }

        let insetX: CGFloat = 10
        let innerWidth = max(1, bounds.width - insetX * 2)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail

        let valueColor = isHovered ? Theme.textPrimary : Theme.textPrimary.withAlphaComponent(0.84)
        let unitColor = isHovered ? Theme.textSecondary : Theme.textTertiary.withAlphaComponent(0.9)

        for (index, line) in summary.lines.enumerated() {
            let y = Self.verticalPadding + CGFloat(index) * (Self.lineHeight + Self.lineSpacing)
            let attr = NSMutableAttributedString(
                string: line.value,
                attributes: [
                    .font: FontSupport.monospacedDigit(size: 11.5, weight: .medium),
                    .foregroundColor: valueColor,
                    .paragraphStyle: style
                ]
            )
            attr.append(NSAttributedString(
                string: " \(line.unit)",
                attributes: [
                    .font: FontSupport.system(size: 11.5, weight: .regular),
                    .foregroundColor: unitColor,
                    .paragraphStyle: style
                ]
            ))
            attr.draw(in: NSRect(x: insetX, y: y, width: innerWidth, height: Self.lineHeight))
        }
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
        isPressed = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
        super.mouseDown(with: event)
        isPressed = false
        needsDisplay = true
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// Collapsible native sidebar with pinned header, scrolling destinations, and pinned footer.
final class HistoryNavigation: NSView {
    static let expandedWidth: CGFloat = 168
    static let collapsedWidth: CGFloat = 56
    static let sectionTitles = HistorySection.sidebarOrder.map(\.title)

    private(set) var currentSection: HistorySection = .overview
    private(set) var isSidebarCollapsed = false
    private(set) var sectionButtons: [SidebarItemButton] = []
    private(set) var archiveSummaryButton: SidebarArchiveSummaryButton?
    private let archiveWrapper = NSView()
    private let footerColumn = NSStackView()
    private var widthConstraint: NSLayoutConstraint?
    private var expandedFooterConstraints: [NSLayoutConstraint] = []
    private var collapsedFooterConstraints: [NSLayoutConstraint] = []

    let navScrollView = NSScrollView()
    let navDocument = FlippedView()
    let footerView = NSView()
    let footerRule = HairlineView(axis: .horizontal, color: Theme.sidebarDivider)

    let collapseButton: NSButton = HomeLinkButton()
    let backButton: NSButton = HomeLinkButton()
    let forwardButton: NSButton = HomeLinkButton()
    let settingsButton = SidebarFooterButton(
        title: "Settings",
        symbolName: "gearshape",
        accessibilityLabel: "Settings",
        toolTipText: "Settings (⌘,)",
        showsTitle: true
    )

    private let groupsStack = NSStackView()
    private var sectionHeaders: [NSTextField] = []
    private let rightRule = HairlineView(axis: .vertical, color: Theme.sidebarDivider)
    private let backdrop = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 0,
        tintColor: Theme.sidebarGlassTint,
        interactive: false,
        fallbackMaterial: .sidebar,
        fallbackColor: Theme.sidebar,
        fallbackBorderColor: nil,
        groupingSpacing: nil
    ))

    /// Artist filter lives in the detail utility strip on dashboard sections.
    let artist = ArtistSearchComboBox()
    var onClearArtist: (() -> Void)?
    let previews = NSStackView()
    let insight = NSTextField(labelWithString: "")

    var onPeriod: ((ListeningPeriod?) -> Void)?
    var onArtist: ((Int) -> Void)?
    var onSection: ((HistorySection) -> Void)?
    var onSettings: (() -> Void)?
    var onArchiveSummary: (() -> Void)?
    var onSidebarCollapsedChanged: ((Bool) -> Void)?
    /// Test hook: production follows the system Reduce Motion setting.
    var reduceMotionOverride: Bool?
    private let sidebarSettler = MotionSettler()

    private let store: DashboardStore
    private lazy var years = ListeningPeriod.years(in: store)
    private lazy var eras = ListeningPeriod.eras(in: store)
    private var periods: [ListeningPeriod] = []
    private var tiles: [PeriodTile] = []
    private var cachedYearTiles: [PeriodTile] = []
    private var cachedEraTiles: [PeriodTile] = []
    private var cachedYearPeriods: [ListeningPeriod] = []
    private var cachedEraPeriods: [ListeningPeriod] = []
    private var artists: [ArtistStat] = []
    private var artistComboIndices: [Int] = []

    init(store: DashboardStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityRole(.group)
        setAccessibilityLabel("Sidebar navigation")

        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let wConstraint = widthAnchor.constraint(equalToConstant: Self.expandedWidth)
        wConstraint.isActive = true
        widthConstraint = wConstraint

        // Window-level top bar hosts the brand mark, Back/Forward, and collapse toggle.
        collapseButton.isBordered = false
        collapseButton.bezelStyle = .inline
        collapseButton.focusRingType = .exterior
        collapseButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle sidebar")
        collapseButton.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        collapseButton.contentTintColor = Theme.textSecondary
        collapseButton.toolTip = "Toggle sidebar (⌘\\)"
        collapseButton.setAccessibilityLabel("Toggle sidebar")
        collapseButton.target = self
        collapseButton.action = #selector(toggleSidebarAction)
        collapseButton.translatesAutoresizingMaskIntoConstraints = false

        for (button, symbol, title, shortcut) in [(backButton, "chevron.left", "Back", "⌘["),
                                                   (forwardButton, "chevron.right", "Forward", "⌘]")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
            button.isBordered = false
            button.bezelStyle = .inline
            button.focusRingType = .exterior
            button.contentTintColor = Theme.textSecondary
            button.setAccessibilityLabel(title)
            button.toolTip = "\(title) (\(shortcut))"
            button.isEnabled = false
            button.translatesAutoresizingMaskIntoConstraints = false
        }

        // Scrolling middle destination list
        navScrollView.hasHorizontalScroller = false
        navScrollView.hasVerticalScroller = true
        navScrollView.autohidesScrollers = true
        navScrollView.drawsBackground = false
        navScrollView.borderType = .noBorder
        navScrollView.horizontalScrollElasticity = .none
        navScrollView.translatesAutoresizingMaskIntoConstraints = false
        navDocument.translatesAutoresizingMaskIntoConstraints = false
        navScrollView.documentView = navDocument

        groupsStack.orientation = .vertical
        groupsStack.alignment = .width
        groupsStack.spacing = 18
        groupsStack.translatesAutoresizingMaskIntoConstraints = false

        for group in HistorySection.sidebarGroups {
            let groupStack = NSStackView()
            groupStack.orientation = .vertical
            groupStack.alignment = .width
            groupStack.spacing = 2
            groupStack.translatesAutoresizingMaskIntoConstraints = false

            if let groupTitle = group.title {
                let header = NSTextField(labelWithString: groupTitle)
                header.font = FontSupport.system(size: 10.5, weight: .medium)
                header.textColor = Theme.textTertiary.withAlphaComponent(0.76)
                header.lineBreakMode = .byTruncatingTail
                header.setAccessibilityRole(.staticText)
                header.setAccessibilityLabel(groupTitle)
                header.translatesAutoresizingMaskIntoConstraints = false
                let headerWrapper = NSView()
                headerWrapper.translatesAutoresizingMaskIntoConstraints = false
                headerWrapper.addSubview(header)
                NSLayoutConstraint.activate([
                    header.leadingAnchor.constraint(equalTo: headerWrapper.leadingAnchor, constant: 10),
                    header.trailingAnchor.constraint(lessThanOrEqualTo: headerWrapper.trailingAnchor, constant: -6),
                    header.topAnchor.constraint(equalTo: headerWrapper.topAnchor),
                    header.bottomAnchor.constraint(equalTo: headerWrapper.bottomAnchor, constant: -4)
                ])
                groupStack.addArrangedSubview(headerWrapper)
                headerWrapper.widthAnchor.constraint(equalTo: groupStack.widthAnchor).isActive = true
                sectionHeaders.append(header)
            }

            for section in group.sections {
                let button = SidebarItemButton(section: section)
                button.target = self
                button.action = #selector(sectionButtonPressed(_:))
                button.tag = section.rawValue
                if section == .years && years.isEmpty {
                    button.isEnabled = false
                    button.toolTip = "No dated records available yet."
                }
                sectionButtons.append(button)
                groupStack.addArrangedSubview(button)
                button.widthAnchor.constraint(equalTo: groupStack.widthAnchor).isActive = true
            }

            groupsStack.addArrangedSubview(groupStack)
            groupStack.widthAnchor.constraint(equalTo: groupsStack.widthAnchor).isActive = true
        }
        syncSelectionHighlight()

        navDocument.addSubview(groupsStack)

        // Pinned footer column with optional archive stamp, hairline, and borderless Settings action
        archiveWrapper.translatesAutoresizingMaskIntoConstraints = false
        if let summary = SidebarArchiveSummary.build(from: store) {
            let button = SidebarArchiveSummaryButton(summary: summary)
            button.target = self
            button.action = #selector(archiveSummaryPressed)
            archiveWrapper.addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: archiveWrapper.leadingAnchor, constant: 9),
                button.trailingAnchor.constraint(equalTo: archiveWrapper.trailingAnchor, constant: -9),
                button.topAnchor.constraint(equalTo: archiveWrapper.topAnchor, constant: 6),
                button.bottomAnchor.constraint(equalTo: archiveWrapper.bottomAnchor, constant: -8)
            ])
            archiveSummaryButton = button
        } else {
            archiveWrapper.isHidden = true
        }

        footerView.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.target = self
        settingsButton.action = #selector(settingsButtonPressed)
        footerView.addSubview(settingsButton)

        footerColumn.orientation = .vertical
        footerColumn.alignment = .width
        footerColumn.spacing = 0
        footerColumn.detachesHiddenViews = true
        footerColumn.translatesAutoresizingMaskIntoConstraints = false
        footerColumn.addArrangedSubview(archiveWrapper)
        footerColumn.addArrangedSubview(footerRule)
        footerColumn.addArrangedSubview(footerView)

        // Artist combobox configured here; placed into detail utility strip by controller.
        artist.placeholderString = ""
        artist.placeholderText = "Find artist…"
        artist.setAccessibilityLabel("Find artist in this period")
        artist.completes = true
        artist.numberOfVisibleItems = 12
        artist.font = FontSupport.system(size: 11.5, weight: .regular)
        artist.controlSize = .small
        artist.target = self
        artist.action = #selector(filter)
        artist.onClear = { [weak self] in self?.onClearArtist?() }

        insight.isHidden = true
        insight.textColor = Theme.raspberryDeep
        insight.font = FontSupport.system(size: 12.5, weight: .medium)
        insight.lineBreakMode = .byTruncatingTail
        insight.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        previews.distribution = .fillEqually
        previews.orientation = .horizontal
        previews.spacing = 10
        previews.isHidden = true

        addSubview(navScrollView)
        addSubview(footerColumn)
        addSubview(rightRule)

        let expandedFooter = [
            settingsButton.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 9),
            settingsButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -9),
            settingsButton.topAnchor.constraint(equalTo: footerView.topAnchor, constant: 8),
            settingsButton.bottomAnchor.constraint(equalTo: footerView.bottomAnchor, constant: -8)
        ]
        let collapsedFooter = [
            settingsButton.centerXAnchor.constraint(equalTo: footerView.centerXAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 38),
            settingsButton.topAnchor.constraint(equalTo: footerView.topAnchor, constant: 8),
            settingsButton.bottomAnchor.constraint(equalTo: footerView.bottomAnchor, constant: -8)
        ]
        expandedFooterConstraints = expandedFooter
        collapsedFooterConstraints = collapsedFooter
        NSLayoutConstraint.activate(expandedFooter)

        NSLayoutConstraint.activate([
            navScrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            navScrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            navScrollView.topAnchor.constraint(equalTo: topAnchor),
            navScrollView.bottomAnchor.constraint(equalTo: footerColumn.topAnchor),

            navDocument.leadingAnchor.constraint(equalTo: navScrollView.contentView.leadingAnchor),
            navDocument.trailingAnchor.constraint(equalTo: navScrollView.contentView.trailingAnchor),
            navDocument.topAnchor.constraint(equalTo: navScrollView.contentView.topAnchor),
            navDocument.widthAnchor.constraint(equalTo: navScrollView.contentView.widthAnchor),

            groupsStack.leadingAnchor.constraint(equalTo: navDocument.leadingAnchor, constant: 9),
            groupsStack.trailingAnchor.constraint(equalTo: navDocument.trailingAnchor, constant: -9),
            groupsStack.topAnchor.constraint(equalTo: navDocument.topAnchor, constant: 14),
            groupsStack.bottomAnchor.constraint(equalTo: navDocument.bottomAnchor, constant: -12),

            archiveWrapper.widthAnchor.constraint(equalTo: footerColumn.widthAnchor),
            footerRule.widthAnchor.constraint(equalTo: footerColumn.widthAnchor),
            footerView.widthAnchor.constraint(equalTo: footerColumn.widthAnchor),

            footerColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerColumn.bottomAnchor.constraint(equalTo: bottomAnchor),

            rightRule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightRule.topAnchor.constraint(equalTo: topAnchor),
            rightRule.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshAppearance() {
        setLayerBackground(Theme.sidebar)
        collapseButton.contentTintColor = Theme.textSecondary
        backButton.contentTintColor = Theme.textSecondary
        forwardButton.contentTintColor = Theme.textSecondary
        for header in sectionHeaders {
            header.textColor = Theme.textTertiary.withAlphaComponent(0.76)
        }
        for button in sectionButtons { button.refreshAppearance() }
        archiveSummaryButton?.refreshAppearance()
        settingsButton.refreshAppearance()
        artist.refreshAppearance()
    }

    func button(for section: HistorySection) -> SidebarItemButton? {
        if let exact = sectionButtons.first(where: { $0.section == section }) {
            return exact
        }
        return sectionButtons.first { $0.section == section.sidebarParent }
    }

    func select(_ section: HistorySection) {
        select(section, preferredYear: nil)
    }

    func select(_ section: HistorySection, preferredYear: Int?) {
        if section.isWorkInProgress {
            select(.overview, preferredYear: preferredYear)
            return
        }
        currentSection = section
        switchSection(preferredYear: preferredYear)
    }

    @objc private func sectionButtonPressed(_ sender: SidebarItemButton) {
        guard sender.isEnabled, !sender.section.isWorkInProgress else { return }
        select(sender.section)
    }

    @objc private func settingsButtonPressed() {
        guard settingsButton.isEnabled else { return }
        onSettings?()
    }

    @objc private func archiveSummaryPressed() {
        onArchiveSummary?()
    }

    func updateArchiveSongCount(_ count: Int?) {
        guard let button = archiveSummaryButton,
              let updated = SidebarArchiveSummary.build(from: store, uniqueSongs: count) else {
            return
        }
        button.update(summary: updated)
    }

    @objc private func toggleSidebarAction() {
        toggleSidebar()
    }

    func toggleSidebar(animated: Bool = true) {
        setSidebarCollapsed(!isSidebarCollapsed, animated: animated)
    }

    func setSidebarCollapsed(_ collapsed: Bool, animated: Bool = true) {
        guard collapsed != isSidebarCollapsed else { return }
        // Finish the previous expansion before disabling its title constraints.
        sidebarSettler.settle()
        isSidebarCollapsed = collapsed
        let targetWidth = collapsed ? Self.collapsedWidth : Self.expandedWidth
        let shouldAnimate = animated
            && window?.isVisible == true
            && !Motion.reducedMotion(reduceMotionOverride)
        func applyCollapsedState() {
            for header in self.sectionHeaders {
                header.superview?.isHidden = true
                header.alphaValue = 0
            }
            self.groupsStack.spacing = 10
            NSLayoutConstraint.deactivate(self.expandedFooterConstraints)
            NSLayoutConstraint.activate(self.collapsedFooterConstraints)
            for button in self.sectionButtons {
                button.isCollapsed = true
            }
            self.settingsButton.isCollapsed = true
            self.archiveWrapper.isHidden = true
        }
        func applyExpandedState() {
            for header in self.sectionHeaders {
                header.superview?.isHidden = false
                header.alphaValue = 1
            }
            self.groupsStack.spacing = 18
            NSLayoutConstraint.deactivate(self.collapsedFooterConstraints)
            NSLayoutConstraint.activate(self.expandedFooterConstraints)
            for button in self.sectionButtons {
                button.isCollapsed = false
            }
            self.settingsButton.isCollapsed = false
            self.archiveWrapper.isHidden = (self.archiveSummaryButton == nil)
        }
        if collapsed {
            applyCollapsedState()
            if shouldAnimate {
                sidebarSettler.animate(
                    duration: Motion.standard,
                    curve: .standard,
                    changes: { self.widthConstraint?.animator().constant = targetWidth },
                    settle: {
                        self.widthConstraint?.constant = targetWidth
                        self.superview?.layoutSubtreeIfNeeded()
                    }
                )
            } else {
                widthConstraint?.constant = targetWidth
                superview?.layoutSubtreeIfNeeded()
            }
        } else {
            if shouldAnimate {
                for header in sectionHeaders {
                    header.superview?.isHidden = true
                    header.alphaValue = 0
                }
                sidebarSettler.animate(
                    duration: Motion.standard,
                    curve: .standard,
                    changes: { self.widthConstraint?.animator().constant = targetWidth },
                    settle: {
                        self.widthConstraint?.constant = targetWidth
                        self.superview?.layoutSubtreeIfNeeded()
                        applyExpandedState()
                        self.superview?.layoutSubtreeIfNeeded()
                    }
                )
            } else {
                widthConstraint?.constant = targetWidth
                superview?.layoutSubtreeIfNeeded()
                applyExpandedState()
                superview?.layoutSubtreeIfNeeded()
            }
        }
        onSidebarCollapsedChanged?(collapsed)
    }

    /// Test seam: synchronously settles an in-flight sidebar width transition
    /// so assertions do not depend on RunLoop/MainActor timer delivery.
    func settleSidebarAnimationForTesting() {
        sidebarSettler.settle()
        superview?.layoutSubtreeIfNeeded()
    }

    private func syncSelectionHighlight() {
        let highlighted = currentSection.sidebarParent
        for button in sectionButtons {
            button.isHidden = false
            button.isSelectedItem = (button.section == highlighted)
        }
    }

    private func switchSection(preferredYear: Int?) {
        let section = currentSection
        artist.isHidden = !section.isDashboard
        artist.isEnabled = section.isDashboard
        insight.isHidden = true
        syncSelectionHighlight()
        onSection?(section)
        switch section {
        case .overview:
            setPeriods([])
            previews.isHidden = true
            onPeriod?(nil)
        case .years:
            setPeriods(years)
            previews.isHidden = periods.isEmpty
            onPeriod?(periods.first { $0.startYear == preferredYear } ?? periods.last)
        case .eras:
            setPeriods(eras)
            previews.isHidden = periods.isEmpty
            onPeriod?(periods.last)
        case .insights, .replay, .statistics, .songs, .discovery, .library, .artists, .albums:
            setPeriods([])
            previews.isHidden = true
        }
    }

    private func setPeriods(_ newPeriods: [ListeningPeriod]) {
        guard newPeriods != periods else { return }
        for tile in tiles {
            previews.removeArrangedSubview(tile)
            tile.removeFromSuperview()
        }
        periods = newPeriods
        guard !newPeriods.isEmpty else {
            tiles = []
            return
        }
        if !cachedYearPeriods.isEmpty, newPeriods == cachedYearPeriods {
            tiles = cachedYearTiles
        } else if !cachedEraPeriods.isEmpty, newPeriods == cachedEraPeriods {
            tiles = cachedEraTiles
        } else {
            tiles = periods.enumerated().map { i, period in
                let tile = PeriodTile(period: period, store: store)
                tile.target = self
                tile.action = #selector(selectTile(_:))
                tile.tag = i
                return tile
            }
            if newPeriods == years {
                cachedYearPeriods = newPeriods
                cachedYearTiles = tiles
            } else if newPeriods == eras {
                cachedEraPeriods = newPeriods
                cachedEraTiles = tiles
            }
        }
        for tile in tiles {
            previews.addArrangedSubview(tile)
        }
    }

    @objc private func selectTile(_ button: NSButton) {
        onPeriod?(periods[button.tag])
    }

    @objc private func filter() {
        let text = artist.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let hit = artists.first(where: { $0.name.localizedCaseInsensitiveCompare(text) == .orderedSame })
                ?? artists.first(where: { $0.name.localizedStandardContains(text) }) else {
            artist.selectText(nil)
            return
        }
        onArtist?(hit.index)
        artist.stringValue = hit.name
        artist.refreshAppearance()
    }

    func update(_ snapshot: DashboardSnapshot) {
        if currentSection == .overview && store.period == nil {
            syncSelectionHighlight()
            previews.isHidden = true
        }
        for (tile, period) in zip(tiles, periods) {
            let isSelected = period == store.period
            if tile.selected != isSelected { tile.selected = isSelected }
            tile.setAccessibilitySelected(isSelected)
        }
        insight.isHidden = true
        if let current = store.period, current.kind == .era, let i = periods.firstIndex(of: current), i > 0,
           periods[i - 1].days.upperBound + 1 == current.days.lowerBound,
           snapshot.selectedArtist == nil,
           let gain = tiles[i].biggestGain(over: tiles[i - 1], store: store) {
            insight.stringValue = gain
            insight.toolTip = gain
            insight.isHidden = false
        }
        let ranked = snapshot.rankedArtists
        let rankedIndices = ranked.map(\.index)
        if rankedIndices != artistComboIndices {
            artistComboIndices = rankedIndices
            artists = ranked
            artist.removeAllItems()
            artist.addItems(withObjectValues: artists.map(\.name))
        }
        let artistText = snapshot.selectedArtistIsUnknown ? "" : snapshot.selectedArtist ?? ""
        if artist.stringValue != artistText {
            artist.stringValue = artistText
            artist.refreshAppearance()
        }
    }
}
