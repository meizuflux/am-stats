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
        SidebarGroup(title: nil, sections: [.overview, .years, .eras]),
        SidebarGroup(title: "Your Music", sections: [.songs, .artists, .albums, .library]),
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

    var isDashboard: Bool { self == .overview || self == .years }

    var title: String {
        switch self {
        case .overview: return "Home"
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
        case .overview: return "house"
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

        let symbol = NSImage(systemSymbolName: section.symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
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
        toolTip = isCollapsed ? section.title : section.toolTipText
    }

    func refreshAppearance() {
        updateAppearance()
    }

    private func updateAppearance() {
        let appearance = effectiveAppearance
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
        if isSelectedItem {
            let background = isPressed
                ? Theme.raspberryBorder.withAlphaComponent(0.75)
                : Theme.sidebarGlassSelected
            applyBackground(background)
            layer?.borderColor = appearance.resolvedCGColor(Theme.raspberryBorder.withAlphaComponent(0.9))
            layer?.borderWidth = 0.75
            iconView.contentTintColor = Theme.raspberryDeep
            captionLabel.textColor = Theme.raspberryDeep
            captionLabel.font = FontSupport.system(size: 13, weight: .semibold)
        } else if isHovered || isPressed {
            let background = isPressed
                ? Theme.sidebarHover.withAlphaComponent(0.95)
                : Theme.sidebarGlassHover
            applyBackground(background)
            layer?.borderColor = nil
            layer?.borderWidth = 0
            iconView.contentTintColor = Theme.textPrimary
            captionLabel.textColor = Theme.textPrimary
            captionLabel.font = FontSupport.system(size: 13, weight: .medium)
        } else {
            applyBackground(NSColor.clear)
            layer?.borderColor = nil
            layer?.borderWidth = 0
            iconView.contentTintColor = Theme.textSecondary
            captionLabel.textColor = Theme.textSecondary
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

        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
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
            let color = isPressed ? Theme.sidebarHover.withAlphaComponent(0.95) : Theme.sidebarGlassHover
            applyBackground(color)
            iconView.contentTintColor = Theme.textPrimary
            captionLabel.textColor = Theme.textPrimary
        } else {
            applyBackground(.clear)
            iconView.contentTintColor = Theme.textSecondary
            captionLabel.textColor = Theme.textSecondary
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

/// Collapsible native sidebar with pinned header, scrolling destinations, and pinned footer.
final class HistoryNavigation: NSView {
    static let expandedWidth: CGFloat = 192
    static let collapsedWidth: CGFloat = 56
    static let sectionTitles = HistorySection.sidebarOrder.map(\.title)

    private(set) var currentSection: HistorySection = .overview
    private(set) var isSidebarCollapsed = false
    private(set) var sectionButtons: [SidebarItemButton] = []
    private var widthConstraint: NSLayoutConstraint?
    private var brandLeadingConstraint: NSLayoutConstraint?
    private var brandCenterXConstraint: NSLayoutConstraint?
    private var brandTitleLeadingConstraint: NSLayoutConstraint?
    private var brandTitleTrailingConstraint: NSLayoutConstraint?
    private var expandedFooterConstraints: [NSLayoutConstraint] = []
    private var collapsedFooterConstraints: [NSLayoutConstraint] = []

    let headerView = NSView()
    let navScrollView = NSScrollView()
    let navDocument = FlippedView()
    let footerView = NSView()
    let footerRule = HairlineView(axis: .horizontal, color: Theme.hairline)

    let collapseButton = NSButton()
    let backButton = NSButton()
    let forwardButton = NSButton()
    let settingsButton = SidebarFooterButton(
        title: "Settings",
        symbolName: "gearshape",
        accessibilityLabel: "Settings",
        toolTipText: "Settings (⌘,)",
        showsTitle: true
    )

    private let brandBadge = BrandBadgeView()
    private let brandTitle = NSTextField(labelWithString: "Listening")
    private let groupsStack = NSStackView()
    private var sectionHeaders: [NSTextField] = []
    private let rightRule = HairlineView(axis: .vertical, color: Theme.hairline)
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

        // Pinned header: calm brand row only (collapse & Back/Forward live in the top chrome bar)
        headerView.translatesAutoresizingMaskIntoConstraints = false
        brandBadge.translatesAutoresizingMaskIntoConstraints = false
        brandTitle.font = FontSupport.system(size: 13.5, weight: .semibold)
        brandTitle.textColor = Theme.textPrimary
        brandTitle.lineBreakMode = .byTruncatingTail
        brandTitle.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(brandBadge)
        headerView.addSubview(brandTitle)

        collapseButton.isBordered = false
        collapseButton.bezelStyle = .inline
        collapseButton.focusRingType = .exterior
        collapseButton.wantsLayer = true
        collapseButton.layer?.cornerRadius = 7
        collapseButton.layer?.cornerCurve = .continuous
        collapseButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle sidebar")
        collapseButton.symbolConfiguration = .init(pointSize: 13.5, weight: .medium)
        collapseButton.contentTintColor = Theme.textSecondary
        collapseButton.toolTip = "Toggle sidebar (⌘\\)"
        collapseButton.setAccessibilityLabel("Toggle sidebar")
        collapseButton.target = self
        collapseButton.action = #selector(toggleSidebarAction)
        collapseButton.translatesAutoresizingMaskIntoConstraints = false

        for (button, symbol, title, shortcut) in [(backButton, "chevron.left", "Back", "⌘["),
                                                   (forwardButton, "chevron.right", "Forward", "⌘]")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.symbolConfiguration = .init(pointSize: 12.5, weight: .semibold)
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
        groupsStack.spacing = 16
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
                header.textColor = Theme.textTertiary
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
                if section == .eras && eras.isEmpty {
                    button.isEnabled = false
                    button.toolTip = "No listening eras available yet."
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

        // Pinned footer with single hairline above and borderless Settings action
        footerView.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.target = self
        settingsButton.action = #selector(settingsButtonPressed)
        footerView.addSubview(settingsButton)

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

        addSubview(headerView)
        addSubview(navScrollView)
        addSubview(footerRule)
        addSubview(footerView)
        addSubview(rightRule)

        let bLeading = brandBadge.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 15)
        let bCenter = brandBadge.centerXAnchor.constraint(equalTo: headerView.centerXAnchor)
        bCenter.isActive = false
        brandLeadingConstraint = bLeading
        brandCenterXConstraint = bCenter
        let titleLeading = brandTitle.leadingAnchor.constraint(equalTo: brandBadge.trailingAnchor, constant: 9)
        let titleTrailing = brandTitle.trailingAnchor.constraint(lessThanOrEqualTo: headerView.trailingAnchor, constant: -12)
        brandTitleLeadingConstraint = titleLeading
        brandTitleTrailingConstraint = titleTrailing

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
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.topAnchor.constraint(equalTo: topAnchor),

            bLeading,
            brandBadge.topAnchor.constraint(equalTo: headerView.topAnchor, constant: NativeChrome.sidebarTopInset),
            brandBadge.widthAnchor.constraint(equalToConstant: 24),
            brandBadge.heightAnchor.constraint(equalToConstant: 24),
            brandBadge.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -14),

            brandTitle.centerYAnchor.constraint(equalTo: brandBadge.centerYAnchor),
            titleLeading,
            titleTrailing,

            navScrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            navScrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            navScrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            navScrollView.bottomAnchor.constraint(equalTo: footerRule.topAnchor),

            navDocument.leadingAnchor.constraint(equalTo: navScrollView.contentView.leadingAnchor),
            navDocument.trailingAnchor.constraint(equalTo: navScrollView.contentView.trailingAnchor),
            navDocument.topAnchor.constraint(equalTo: navScrollView.contentView.topAnchor),
            navDocument.widthAnchor.constraint(equalTo: navScrollView.contentView.widthAnchor),

            groupsStack.leadingAnchor.constraint(equalTo: navDocument.leadingAnchor, constant: 9),
            groupsStack.trailingAnchor.constraint(equalTo: navDocument.trailingAnchor, constant: -9),
            groupsStack.topAnchor.constraint(equalTo: navDocument.topAnchor, constant: 4),
            groupsStack.bottomAnchor.constraint(equalTo: navDocument.bottomAnchor, constant: -12),

            footerRule.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerRule.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerRule.bottomAnchor.constraint(equalTo: footerView.topAnchor),

            footerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: bottomAnchor),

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
        brandTitle.textColor = Theme.textPrimary
        for header in sectionHeaders {
            header.textColor = Theme.textTertiary
        }
        for button in sectionButtons { button.refreshAppearance() }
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
        currentSection = section
        switchSection(preferredYear: preferredYear)
    }

    @objc private func sectionButtonPressed(_ sender: SidebarItemButton) {
        guard sender.isEnabled else { return }
        select(sender.section)
    }

    @objc private func settingsButtonPressed() {
        guard settingsButton.isEnabled else { return }
        onSettings?()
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
            self.brandBadge.isHidden = false
            self.brandTitle.isHidden = true
            for header in self.sectionHeaders {
                header.superview?.isHidden = true
                header.alphaValue = 0
            }
            self.groupsStack.spacing = 10
            self.brandTitleLeadingConstraint?.isActive = false
            self.brandTitleTrailingConstraint?.isActive = false
            self.brandLeadingConstraint?.isActive = false
            self.brandCenterXConstraint?.isActive = true
            NSLayoutConstraint.deactivate(self.expandedFooterConstraints)
            NSLayoutConstraint.activate(self.collapsedFooterConstraints)
            for button in self.sectionButtons {
                button.isCollapsed = true
            }
            self.settingsButton.isCollapsed = true
        }
        func applyExpandedState() {
            self.brandBadge.isHidden = false
            self.brandTitle.isHidden = false
            for header in self.sectionHeaders {
                header.superview?.isHidden = false
                header.alphaValue = 1
            }
            self.groupsStack.spacing = 16
            self.brandCenterXConstraint?.isActive = false
            self.brandLeadingConstraint?.isActive = true
            NSLayoutConstraint.deactivate(self.collapsedFooterConstraints)
            NSLayoutConstraint.activate(self.expandedFooterConstraints)
            self.brandTitleLeadingConstraint?.isActive = true
            self.brandTitleTrailingConstraint?.isActive = true
            for button in self.sectionButtons {
                button.isCollapsed = false
            }
            self.settingsButton.isCollapsed = false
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
                brandBadge.isHidden = false
                for header in sectionHeaders {
                    header.superview?.isHidden = true
                    header.alphaValue = 0
                }
                sidebarSettler.animate(
                    duration: Motion.standard,
                    curve: .standard,
                    changes: { self.widthConstraint?.animator().constant = targetWidth },
                    settle: {
                        // Width must already be expanded before the title
                        // constraints activate, otherwise Auto Layout sees the
                        // leading/trailing title pair inside a 56pt sidebar and
                        // logs a conflict on the settle frame.
                        self.widthConstraint?.constant = targetWidth
                        self.superview?.layoutSubtreeIfNeeded()
                        applyExpandedState()
                        self.superview?.layoutSubtreeIfNeeded()
                    }
                )
            } else {
                // Expand width and lay out first, then activate the title
                // constraints so they never conflict with the collapsed width.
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
