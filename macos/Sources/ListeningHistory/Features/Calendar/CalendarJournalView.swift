import AppKit
import QuartzCore

/// Transparent document spacer that gives `NSScrollView` the exact physical
/// height of the virtualized calendar journal without allocating offscreen layers.
private final class CalendarJournalDocumentSpacer: NSView {
    override var isFlipped: Bool { true }
}

/// Pinned sticky month header bar floating inside the journal viewport.
private final class CalendarStickyMonthHeader: NSView {
    private let bgLayer = LayerSurfaceView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let bottomLine = HairlineView(axis: .horizontal, color: Theme.hairline)
    private var hasActiveListening = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        bgLayer.backgroundColorProvider = { Theme.canvas }
        bgLayer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bgLayer)

        titleLabel.font = FontSupport.system(size: 16.5, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        metaLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        metaLabel.textColor = Theme.textSecondary
        metaLabel.alignment = .right
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        bottomLine.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(metaLabel)
        addSubview(bottomLine)

        NSLayoutConstraint.activate([
            bgLayer.leadingAnchor.constraint(equalTo: leadingAnchor),
            bgLayer.trailingAnchor.constraint(equalTo: trailingAnchor),
            bgLayer.topAnchor.constraint(equalTo: topAnchor),
            bgLayer.bottomAnchor.constraint(equalTo: bottomAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            metaLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            metaLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            metaLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),

            bottomLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var displayedTitle: String { titleLabel.stringValue }

    func update(month: CalendarJournalMonth, thresholdDays: Int, animateTransition: Bool = false) {
        let changed = titleLabel.stringValue != month.title
        if changed && animateTransition && !isHidden {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.14
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            titleLabel.layer?.add(fade, forKey: "monthCrossfade")
            metaLabel.layer?.add(fade, forKey: "monthCrossfade")
        }
        titleLabel.stringValue = month.title
        hasActiveListening = month.totalMilliseconds > 0
        if month.totalMilliseconds > 0 {
            metaLabel.stringValue = "\(FormatSupport.formatDuration(milliseconds: month.totalMilliseconds)) · \(month.activeDays)d"
            metaLabel.textColor = Theme.textSecondary
        } else if month.isInRange {
            metaLabel.stringValue = "No data"
            metaLabel.textColor = Theme.textTertiary
        } else {
            metaLabel.stringValue = "Outside span"
            metaLabel.textColor = Theme.textTertiary
        }
    }

    func refreshAppearance() {
        bgLayer.setLayerBackground(Theme.canvas)
        titleLabel.textColor = Theme.textPrimary
        metaLabel.textColor = hasActiveListening ? Theme.textSecondary : Theme.textTertiary
    }
}

/// Floating glass year selector pill (`2026 ⌄`) positioned above the right-hand month wheel.
/// Displays the currently visible year and opens a clean menu of active years on click.
@MainActor
private final class CalendarYearPillView: NSControl {
    var onSelectYear: ((Int) -> Void)?

    private let backdrop = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 12,
        tintColor: Theme.sidebarGlassTint,
        interactive: true,
        fallbackMaterial: .hudWindow,
        fallbackColor: Theme.surface,
        fallbackBorderColor: Theme.borderSubtle,
        fallbackBorderWidth: 0.75,
        groupingSpacing: nil
    ))
    private let hoverOverlay = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var years: [Int] = []
    private var selectedYear: Int?
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    var displayedYear: Int? { selectedYear }
    var optionCount: Int { years.count }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = Theme.cardShadowColor.cgColor
        layer?.shadowOpacity = 0.24
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        translatesAutoresizingMaskIntoConstraints = false

        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        hoverOverlay.wantsLayer = true
        hoverOverlay.layer?.cornerRadius = 12
        hoverOverlay.layer?.cornerCurve = .continuous
        hoverOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hoverOverlay)

        titleLabel.font = FontSupport.monospacedDigit(size: 12, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        chevronView.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
        chevronView.contentTintColor = Theme.textSecondary
        chevronView.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [titleLabel, chevronView])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            hoverOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            hoverOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            hoverOverlay.topAnchor.constraint(equalTo: topAnchor),
            hoverOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),

            row.centerXAnchor.constraint(equalTo: centerXAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel("Calendar year")
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(years: [Int], currentYear: Int?) {
        self.years = years.sorted(by: >)
        updateCurrentYear(currentYear)
        chevronView.isHidden = self.years.count <= 1
    }

    func updateCurrentYear(_ year: Int?) {
        guard selectedYear != year || titleLabel.stringValue.isEmpty else { return }
        selectedYear = year
        let text = year.map(String.init) ?? "—"
        titleLabel.stringValue = text
        setAccessibilityValue(text)
    }

    func refreshAppearance() {
        backdrop.refreshSurface()
        titleLabel.textColor = Theme.textPrimary
        chevronView.contentTintColor = Theme.textSecondary
        applyStyle()
    }

    override func resetCursorRects() {
        if years.count > 1 {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyStyle()
    }

    override func mouseDown(with event: NSEvent) {
        guard !years.isEmpty else { return }
        let menu = NSMenu(title: "Year")
        menu.autoenablesItems = false
        for year in years {
            let item = NSMenuItem(title: String(year), action: #selector(yearMenuItemPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = year
            item.state = (year == selectedYear) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: menu.items.first(where: { $0.state == .on }), at: NSPoint(x: 0, y: -4), in: self)
    }

    @objc private func yearMenuItemPicked(_ sender: NSMenuItem) {
        let year = sender.tag
        updateCurrentYear(year)
        onSelectYear?(year)
    }

    private func applyStyle() {
        hoverOverlay.layer?.backgroundColor = (isHovered && years.count > 1)
            ? Theme.surfaceHover.withAlphaComponent(0.45).cgColor
            : NSColor.clear.cgColor
    }
}

/// One slot inside the fixed-center infinite month wheel.
private final class CalendarMonthWheelSlot: NSControl {
    private let label = NSTextField(labelWithString: "")
    private var monthIndex: Int?
    private var isCenterSlot = false
    private var isHovered = false
    private var onClick: ((Int) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(onClick: @escaping (Int) -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    var displayedText: String { label.stringValue }

    func configure(monthIndex: Int?, text: String, tooltip: String?, offset: Int, hasListening: Bool) {
        self.monthIndex = monthIndex
        self.isCenterSlot = (offset == 0)
        isHidden = (monthIndex == nil)
        label.stringValue = text
        toolTip = tooltip
        setAccessibilityLabel(tooltip ?? text)
        setAccessibilitySelected(isCenterSlot)

        let distance = abs(offset)
        let fontSize: CGFloat
        let weight: NSFont.Weight
        let alpha: CGFloat
        switch distance {
        case 0:
            fontSize = 11.5
            weight = .semibold
            alpha = 1.0
        case 1:
            fontSize = 11.0
            weight = .medium
            alpha = hasListening ? 0.84 : 0.40
        case 2:
            fontSize = 10.5
            weight = .medium
            alpha = hasListening ? 0.68 : 0.32
        case 3:
            fontSize = 10.5
            weight = .regular
            alpha = hasListening ? 0.54 : 0.25
        case 4:
            fontSize = 10.0
            weight = .regular
            alpha = hasListening ? 0.42 : 0.20
        case 5:
            fontSize = 9.5
            weight = .regular
            alpha = hasListening ? 0.31 : 0.15
        case 6:
            fontSize = 9.5
            weight = .regular
            alpha = hasListening ? 0.22 : 0.11
        default:
            fontSize = 9.0
            weight = .regular
            alpha = 0.08
        }
        label.font = FontSupport.system(size: fontSize, weight: weight)
        label.textColor = NSColor(white: 1.0, alpha: isHovered && !isCenterSlot ? 0.94 : alpha)
        layer?.backgroundColor = (isHovered && !isCenterSlot && monthIndex != nil)
            ? Theme.surfaceHover.withAlphaComponent(0.6).cgColor
            : NSColor.clear.cgColor
    }

    override func resetCursorRects() {
        if monthIndex != nil && !isCenterSlot {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard monthIndex != nil, !isCenterSlot else { return }
        isHovered = true
        layer?.backgroundColor = Theme.surfaceHover.withAlphaComponent(0.6).cgColor
        label.textColor = NSColor(white: 1.0, alpha: 0.94)
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        if let monthIndex {
            onClick?(monthIndex)
        }
    }
}

/// Fixed-center 12-month infinite wheel.
/// The center highlight box stays fixed while the month track springs cleanly on discrete month changes.
@MainActor
private final class CalendarMonthWheelView: NSView {
    static let visibleTopRadius = 5     // 5 above + center + 6 below = 12 visible months
    static let visibleBottomRadius = 6
    static let overscanTopRadius = 6
    static let overscanBottomRadius = 7
    static let slotHeight: CGFloat = 20
    static let verticalPadding: CGFloat = 6
    static let capsuleWidth: CGFloat = 74
    static var visibleSlotTotal: Int { visibleTopRadius + 1 + visibleBottomRadius }
    static var capsuleHeight: CGFloat {
        CGFloat(visibleSlotTotal) * slotHeight + verticalPadding * 2
    }

    var onSelectMonthIndex: ((Int) -> Void)?

    private let backdrop = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 16,
        tintColor: Theme.sidebarGlassTint,
        interactive: false,
        fallbackMaterial: .hudWindow,
        fallbackColor: Theme.surface,
        fallbackBorderColor: Theme.borderSubtle,
        fallbackBorderWidth: 0.75,
        groupingSpacing: nil
    ))
    private let clipContainer = FlippedView()
    private let centerHighlightBox = NSView()
    private let wheelTrack = FlippedView()
    private var slots: [(offset: Int, view: CalendarMonthWheelSlot)] = []

    private var months: [CalendarJournalMonth] = []
    private(set) var currentIndex: Int?

    override var isFlipped: Bool { true }

    var centerHighlightFrame: NSRect { centerHighlightBox.frame }
    var visibleSlotTitles: [String] {
        slots
            .filter { $0.offset >= -Self.visibleTopRadius && $0.offset <= Self.visibleBottomRadius && !$0.view.isHidden }
            .map { $0.view.displayedText }
    }
    var visibleSlotCount: Int { Self.visibleSlotTotal }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = Theme.cardShadowColor.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        translatesAutoresizingMaskIntoConstraints = false

        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        clipContainer.translatesAutoresizingMaskIntoConstraints = false
        clipContainer.wantsLayer = true
        clipContainer.layer?.cornerRadius = 16
        clipContainer.layer?.cornerCurve = .continuous
        clipContainer.layer?.masksToBounds = true
        addSubview(clipContainer)

        // Fixed highlight box permanently centered at offset 0 (no side accent chip).
        centerHighlightBox.wantsLayer = true
        centerHighlightBox.layer?.cornerRadius = 6.5
        centerHighlightBox.layer?.backgroundColor = Theme.sidebarActive.cgColor
        centerHighlightBox.frame = NSRect(
            x: 6,
            y: Self.verticalPadding + CGFloat(Self.visibleTopRadius) * Self.slotHeight,
            width: Self.capsuleWidth - 12,
            height: Self.slotHeight
        )
        clipContainer.addSubview(centerHighlightBox)

        wheelTrack.wantsLayer = true
        wheelTrack.frame = NSRect(x: 0, y: 0, width: Self.capsuleWidth, height: Self.capsuleHeight)
        clipContainer.addSubview(wheelTrack)

        for offset in (-Self.overscanTopRadius)...Self.overscanBottomRadius {
            let slot = CalendarMonthWheelSlot { [weak self] idx in
                self?.onSelectMonthIndex?(idx)
            }
            let y = Self.verticalPadding + CGFloat(offset + Self.visibleTopRadius) * Self.slotHeight
            slot.frame = NSRect(x: 6, y: y, width: Self.capsuleWidth - 12, height: Self.slotHeight)
            wheelTrack.addSubview(slot)
            slots.append((offset: offset, view: slot))
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.capsuleWidth),
            heightAnchor.constraint(equalToConstant: Self.capsuleHeight),

            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            clipContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            clipContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            clipContainer.topAnchor.constraint(equalTo: topAnchor),
            clipContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        setAccessibilityRole(.group)
        setAccessibilityLabel("Month selector wheel")
    }

    required init?(coder: NSCoder) { fatalError() }

    func setMonths(_ newMonths: [CalendarJournalMonth]) {
        months = newMonths
        if let currentIndex, !months.indices.contains(currentIndex) {
            self.currentIndex = nil
        }
    }

    func selectMonthIndex(_ index: Int?, animated: Bool, reducedMotion: Bool) {
        guard let index, months.indices.contains(index) else {
            currentIndex = nil
            for slot in slots {
                slot.view.configure(monthIndex: nil, text: "", tooltip: nil, offset: slot.offset, hasListening: false)
            }
            return
        }

        let previous = currentIndex
        currentIndex = index
        let changed = (previous != nil && previous != index)
        let delta = previous.map { index - $0 } ?? 0

        for slot in slots {
            let targetIdx = index + slot.offset
            if months.indices.contains(targetIdx) {
                let m = months[targetIdx]
                slot.view.configure(
                    monthIndex: targetIdx,
                    text: m.shortTitle,
                    tooltip: m.title,
                    offset: slot.offset,
                    hasListening: m.totalMilliseconds > 0
                )
            } else {
                slot.view.configure(monthIndex: nil, text: "", tooltip: nil, offset: slot.offset, hasListening: false)
            }
        }

        guard let trackLayer = wheelTrack.layer else { return }
        if changed && animated && !reducedMotion && window != nil && delta != 0 {
            let presentationOffset = (trackLayer.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat) ?? 0
            let clampedSteps = CGFloat(max(-3, min(3, delta)))
            let fromY = presentationOffset + clampedSteps * Self.slotHeight

            let spring = CASpringAnimation(keyPath: "transform.translation.y")
            spring.fromValue = fromY
            spring.toValue = 0.0
            spring.mass = 1.0
            spring.stiffness = 430
            spring.damping = 26
            spring.initialVelocity = 0
            spring.duration = spring.settlingDuration
            spring.fillMode = .backwards
            spring.isRemovedOnCompletion = true
            trackLayer.add(spring, forKey: "wheelRollSpring")
        } else if !animated || reducedMotion {
            trackLayer.removeAnimation(forKey: "wheelRollSpring")
            trackLayer.transform = CATransform3DIdentity
        }
    }

    func refreshAppearance() {
        backdrop.refreshSurface()
        centerHighlightBox.layer?.backgroundColor = Theme.sidebarActive.cgColor
    }
}

/// Primary Calendar (`.years`) destination:
/// - Clean top bar with Journal / Year (3×4 / 4×3) mode switcher, active artist filter chip, and hover readout
/// - Full-width continuous infinite-scroll virtualized Metal canvas across all active listening years
/// - Right-hand floating controls: `2026 ⌄` year dropdown pill directly above a fixed-center infinite month wheel
///   (Journal mode), plus a compact bottom-right `Less … More` intensity legend pill
/// - Pinned sticky month header bar synced to scroll offset
/// - Resizable bottom-docked `CalendarDayInspectorView` drawer (only opens when a day is selected)
@MainActor
final class CalendarJournalView: NSView {
    static let floatingRightMargin: CGFloat = 16
    static let floatingControlClearance: CGFloat = 16
    static let yearPillHeight: CGFloat = 30

    // Public callbacks wired by DashboardWindowController
    var onSelectYear: ((Int) -> Void)?
    var onSelectAllYears: (() -> Void)?
    var onSelectMonth: ((Int, Int) -> Void)?
    var onSelectDay: ((String) -> Void)?
    var onClearDay: (() -> Void)?
    var onStepDay: ((Int) -> Void)?
    var onClearArtistFilter: (() -> Void)?
    var onToggleArtist: ((Int) -> Void)?
    var onOpenDetail: ((MusicRoute) -> Void)?
    var onEscape: (() -> Void)?

    // Subviews exposed for focused testing
    let metalView = CalendarJournalMetalView()
    let scrollView = NSScrollView()
    let inspectorView = CalendarDayInspectorView()
    private let viewportContainer = FlippedView()
    private let documentSpacer = CalendarJournalDocumentSpacer()
    private let stickyHeader = CalendarStickyMonthHeader()
    private let topBar = LayerSurfaceView()
    private let topDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let titleLabel = NSTextField(labelWithString: "Calendar")
    private let modeControl = NSSegmentedControl(labels: ["Journal", "Year"], trackingMode: .selectOne, target: nil, action: nil)
    private let hoverLabel = NSTextField(labelWithString: "")
    private let filterChip = FilterChipButton()

    // Right-hand floating navigation stack: [ 2026 ⌄ ] above fixed-center infinite month wheel + bottom-right legend
    private let rightDockStack = NSStackView()
    private let yearPill = CalendarYearPillView()
    private let monthWheel = CalendarMonthWheelView()

    private let floatingLegendPill = NSView()
    private let legendBackdrop = LiquidGlassSurfaceView(configuration: .init(
        style: .regular,
        cornerRadius: 10,
        tintColor: Theme.sidebarGlassTint,
        interactive: false,
        fallbackMaterial: .hudWindow,
        fallbackColor: Theme.surface,
        fallbackBorderColor: Theme.borderSubtle,
        fallbackBorderWidth: 0.75,
        groupingSpacing: nil
    ))
    private let legendStack = NSStackView()
    private var legendSwatches: [NSView] = []

    // Interaction-only smooth scroll animation (clicking a month on the wheel or switching years)
    nonisolated(unsafe) private var scrollAnimationTimer: Timer?
    private var scrollAnimStartY: CGFloat = 0
    private var scrollAnimTargetY: CGFloat = 0
    private var scrollAnimStartTime: TimeInterval = 0
    private var scrollAnimDuration: TimeInterval = 0.28

    // Layout constraints for resizable bottom-docked day drawer
    private var inspectorHeightConstraint: NSLayoutConstraint?
    private var preferredInspectorHeight: CGFloat = CalendarDayInspectorView.defaultHeight
    private var viewportBottomToContainer: NSLayoutConstraint?
    private var viewportBottomToInspector: NSLayoutConstraint?
    private var stickyTopConstraint: NSLayoutConstraint?
    private var stickyLeadingConstraint: NSLayoutConstraint?
    private var stickyWidthConstraint: NSLayoutConstraint?
    private var stickyHeightConstraint: NSLayoutConstraint?
    private var lastViewportWidth: CGFloat = 0

    // State
    private struct DatasetCacheKey: Equatable {
        let years: [Int]
        let validRange: ClosedRange<Int>
        let artistName: String?
        let dailyTotals: [Int: Int64]
    }
    private(set) var mode: CalendarJournalMode = .journal
    private(set) var dataset: CalendarJournalDataset = .empty
    private(set) var availableYears: [Int] = []
    private(set) var activeYearFilter: Int?
    private(set) var selectedDayISO: String?
    private(set) var isInspectorOpen = false
    private var hasConfiguredOnce = false
    private var lastDatasetCacheKey: DatasetCacheKey?
    private var inFlightYearJumpTarget: Int?
    private var activeMonthIndexValue: Int?
    private var inspectorDragGrabOffsetY: CGFloat = 6

    // Diagnostics / test hooks
    var stickyHeaderMonthTitle: String? {
        stickyHeader.isHidden ? nil : stickyHeader.displayedTitle
    }
    var isStickyHeaderVisible: Bool { !stickyHeader.isHidden }
    var activeMonthCount: Int { dataset.months.count }
    var currentScrollY: CGFloat { scrollView.contentView.bounds.origin.y }
    var yearOptionCount: Int { yearPill.optionCount }
    var displayedYear: Int? { yearPill.displayedYear }
    var displayedActiveMonth: Int? {
        guard let idx = activeMonthIndexValue, dataset.months.indices.contains(idx) else { return nil }
        return dataset.months[idx].month
    }
    var displayedActiveMonthIndex: Int? { activeMonthIndexValue }
    var isMonthDockVisible: Bool { !monthWheel.isHidden }
    var monthShortcutCount: Int { monthWheel.visibleSlotCount }
    var wheelVisibleMonthTitles: [String] { monthWheel.visibleSlotTitles }
    var wheelCenterHighlightFrame: NSRect { monthWheel.centerHighlightFrame }
    var inspectorHeight: CGFloat { inspectorHeightConstraint?.constant ?? preferredInspectorHeight }
    var floatingYearPillFrame: NSRect {
        viewportContainer.convert(yearPill.bounds, from: yearPill)
    }
    var floatingMonthWheelFrame: NSRect {
        viewportContainer.convert(monthWheel.bounds, from: monthWheel)
    }
    var floatingLegendPillFrame: NSRect { floatingLegendPill.frame }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        scrollAnimationTimer?.invalidate()
        scrollAnimationTimer = nil
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            cancelScrollAnimation()
        }
    }

    private func setup() {
        wantsLayer = true
        setLayerBackground(Theme.canvas)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Calendar journal")

        buildTopBar()
        buildFloatingControls()

        viewportContainer.translatesAutoresizingMaskIntoConstraints = false
        viewportContainer.wantsLayer = true
        viewportContainer.clipsToBounds = true

        metalView.translatesAutoresizingMaskIntoConstraints = false
        metalView.layoutLeadingInset = 0
        metalView.layoutTrailingInset = Self.floatingRightMargin + CalendarMonthWheelView.capsuleWidth + Self.floatingControlClearance
        metalView.onSelectDay = { [weak self] iso in
            guard let self else { return }
            self.selectedDayISO = iso
            self.refreshInspectorNeighbors()
            self.setInspectorOpen(true)
            self.onSelectDay?(iso)
            self.scrollToDay(iso: iso)
        }
        metalView.onClearDay = { [weak self] in
            guard let self else { return }
            self.selectedDayISO = nil
            self.refreshInspectorNeighbors()
            self.setInspectorOpen(false)
            self.onClearDay?()
        }
        metalView.onSelectMonth = { [weak self] year, month in
            guard let self else { return }
            if self.mode == .yearOverview {
                self.setMode(.journal, scrollToMonth: (year, month))
            }
            self.onSelectMonth?(year, month)
        }
        metalView.onHoverText = { [weak self] text in
            self?.hoverLabel.stringValue = text ?? ""
            self?.hoverLabel.toolTip = text
        }
        metalView.onEscape = { [weak self] in
            self?.onEscape?()
        }
        metalView.onRequestRevealDocRect = { [weak self] docRect in
            self?.revealDocRect(docRect)
        }

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.documentView = documentSpacer
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        stickyHeader.isHidden = true
        stickyHeader.translatesAutoresizingMaskIntoConstraints = false

        viewportContainer.addSubview(scrollView)
        viewportContainer.addSubview(metalView)
        viewportContainer.addSubview(stickyHeader)
        viewportContainer.addSubview(rightDockStack)
        viewportContainer.addSubview(floatingLegendPill)

        inspectorView.translatesAutoresizingMaskIntoConstraints = false
        inspectorView.isHidden = true
        inspectorView.onClose = { [weak self] in
            guard let self else { return }
            self.selectedDayISO = nil
            self.refreshInspectorNeighbors()
            self.setInspectorOpen(false)
            self.onClearDay?()
        }
        inspectorView.onStepDay = { [weak self] delta in
            self?.handleInspectorStepDay(delta)
        }
        inspectorView.onJumpToDay = { [weak self] iso in
            guard let self else { return }
            self.selectedDayISO = iso
            self.refreshInspectorNeighbors()
            self.setInspectorOpen(true)
            self.onSelectDay?(iso)
            self.scrollToDay(iso: iso)
        }
        inspectorView.onToggleArtist = { [weak self] idx in
            self?.onToggleArtist?(idx)
        }
        inspectorView.onOpenDetail = { [weak self] route in
            self?.onOpenDetail?(route)
        }
        inspectorView.onDragResizeBegan = { [weak self] grabOffsetY in
            self?.inspectorDragGrabOffsetY = grabOffsetY
        }
        inspectorView.onDragResizeWindowPoint = { [weak self] windowPoint in
            guard let self else { return }
            let localY = self.convert(windowPoint, from: nil).y
            let desiredTopY = localY - self.inspectorDragGrabOffsetY
            let desiredHeight = self.bounds.height - desiredTopY
            self.setInspectorHeight(desiredHeight)
        }
        inspectorView.onDragResizeEnded = { [weak self] in
            self?.syncLayoutAndMetal(force: false)
        }

        topBar.translatesAutoresizingMaskIntoConstraints = false
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        addSubview(topBar)
        addSubview(topDivider)
        addSubview(viewportContainer)
        addSubview(inspectorView)

        let bottomToContainer = viewportContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
        let bottomToInspector = viewportContainer.bottomAnchor.constraint(equalTo: inspectorView.topAnchor)
        // Strictly below `.windowSizeStayPut` (500) so resizing the drawer NEVER resizes the host NSWindow.
        let inspHeight = inspectorView.heightAnchor.constraint(equalToConstant: preferredInspectorHeight)
        inspHeight.priority = NSLayoutConstraint.Priority(460)
        self.viewportBottomToContainer = bottomToContainer
        self.viewportBottomToInspector = bottomToInspector
        self.inspectorHeightConstraint = inspHeight

        let stickyTop = stickyHeader.topAnchor.constraint(equalTo: viewportContainer.topAnchor)
        let stickyLead = stickyHeader.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor, constant: 24)
        let stickyW = stickyHeader.widthAnchor.constraint(equalToConstant: 400)
        let stickyH = stickyHeader.heightAnchor.constraint(equalToConstant: 40)
        self.stickyTopConstraint = stickyTop
        self.stickyLeadingConstraint = stickyLead
        self.stickyWidthConstraint = stickyW
        self.stickyHeightConstraint = stickyH

        // Keep floating dock vertical constraints below `.windowSizeStayPut` (500) so they never force window height.
        let dockCenterY = rightDockStack.centerYAnchor.constraint(equalTo: viewportContainer.centerYAnchor, constant: -8)
        dockCenterY.priority = NSLayoutConstraint.Priority(240)
        let dockTopMin = rightDockStack.topAnchor.constraint(greaterThanOrEqualTo: viewportContainer.topAnchor, constant: 14)
        dockTopMin.priority = NSLayoutConstraint.Priority(260)
        let dockBottomMax = rightDockStack.bottomAnchor.constraint(lessThanOrEqualTo: floatingLegendPill.topAnchor, constant: -10)
        dockBottomMax.priority = NSLayoutConstraint.Priority(260)
        let legendBottom = floatingLegendPill.bottomAnchor.constraint(equalTo: viewportContainer.bottomAnchor, constant: -12)
        legendBottom.priority = NSLayoutConstraint.Priority(270)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 48),

            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDivider.topAnchor.constraint(equalTo: topBar.bottomAnchor),

            viewportContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewportContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewportContainer.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            bottomToContainer,

            scrollView.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: viewportContainer.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: viewportContainer.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: viewportContainer.bottomAnchor),

            metalView.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: viewportContainer.trailingAnchor),
            metalView.topAnchor.constraint(equalTo: viewportContainer.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: viewportContainer.bottomAnchor),

            stickyTop,
            stickyLead,
            stickyW,
            stickyH,

            rightDockStack.trailingAnchor.constraint(equalTo: viewportContainer.trailingAnchor, constant: -Self.floatingRightMargin),
            dockCenterY,
            dockTopMin,
            dockBottomMax,

            floatingLegendPill.trailingAnchor.constraint(equalTo: viewportContainer.trailingAnchor, constant: -Self.floatingRightMargin),
            legendBottom,
            floatingLegendPill.heightAnchor.constraint(equalToConstant: 26),

            inspectorView.leadingAnchor.constraint(equalTo: leadingAnchor),
            inspectorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspectorView.bottomAnchor.constraint(equalTo: bottomAnchor),
            inspHeight
        ])

        refreshAppearance()
    }

    override func scrollWheel(with event: NSEvent) {
        cancelScrollAnimation()
        let local = convert(event.locationInWindow, from: nil)
        if !inspectorView.isHidden && inspectorView.frame.contains(local) {
            super.scrollWheel(with: event)
            return
        }
        // Scrolling anywhere over the calendar or right-hand wheel rolls the infinite calendar smoothly.
        scrollView.scrollWheel(with: event)
    }

    private func buildTopBar() {
        topBar.backgroundColorProvider = { Theme.canvas }

        titleLabel.font = FontSupport.system(size: 16, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary

        modeControl.selectedSegment = CalendarJournalMode.journal.rawValue
        modeControl.segmentStyle = .rounded
        modeControl.controlSize = .regular
        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))
        modeControl.setAccessibilityLabel("Calendar view mode")
        modeControl.setWidth(66, forSegment: 0)
        modeControl.setWidth(56, forSegment: 1)

        filterChip.target = self
        filterChip.action = #selector(clearArtistPressed)
        filterChip.isHidden = true

        hoverLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        hoverLabel.textColor = Theme.textSecondary
        hoverLabel.alignment = .right
        hoverLabel.lineBreakMode = .byTruncatingTail
        hoverLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hoverLabel.translatesAutoresizingMaskIntoConstraints = false

        let leftStack = NSStackView(views: [titleLabel, modeControl, filterChip])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 12
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        topBar.addSubview(leftStack)
        topBar.addSubview(hoverLabel)

        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 18),
            leftStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: hoverLabel.leadingAnchor, constant: -16),

            hoverLabel.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -18),
            hoverLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
        ])
    }

    private func buildFloatingControls() {
        yearPill.onSelectYear = { [weak self] year in
            self?.jumpToYearFromPill(year)
        }
        NSLayoutConstraint.activate([
            yearPill.widthAnchor.constraint(equalToConstant: CalendarMonthWheelView.capsuleWidth),
            yearPill.heightAnchor.constraint(equalToConstant: Self.yearPillHeight)
        ])

        monthWheel.onSelectMonthIndex = { [weak self] idx in
            self?.jumpToMonthIndexFromWheel(idx)
        }

        rightDockStack.orientation = .vertical
        rightDockStack.alignment = .centerX
        rightDockStack.spacing = 10
        rightDockStack.translatesAutoresizingMaskIntoConstraints = false
        rightDockStack.addArrangedSubview(yearPill)
        rightDockStack.addArrangedSubview(monthWheel)

        // Compact floating bottom-right intensity legend pill synced to Theme.calendarLegendColors.
        floatingLegendPill.translatesAutoresizingMaskIntoConstraints = false
        floatingLegendPill.wantsLayer = true
        floatingLegendPill.layer?.masksToBounds = false
        floatingLegendPill.layer?.shadowColor = Theme.cardShadowColor.cgColor
        floatingLegendPill.layer?.shadowOpacity = 0.22
        floatingLegendPill.layer?.shadowRadius = 10
        floatingLegendPill.layer?.shadowOffset = CGSize(width: 0, height: -2)

        legendBackdrop.translatesAutoresizingMaskIntoConstraints = false
        floatingLegendPill.addSubview(legendBackdrop)

        legendStack.orientation = .horizontal
        legendStack.alignment = .centerY
        legendStack.spacing = 3.5
        legendStack.translatesAutoresizingMaskIntoConstraints = false
        let less = NSTextField(labelWithString: "Less")
        less.font = FontSupport.system(size: 9, weight: .medium)
        less.textColor = Theme.textTertiary
        legendStack.addArrangedSubview(less)

        legendSwatches.removeAll()
        for color in Theme.calendarLegendColors {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 2.5
            dot.layer?.backgroundColor = color.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8)
            ])
            legendSwatches.append(dot)
            legendStack.addArrangedSubview(dot)
        }
        let more = NSTextField(labelWithString: "More")
        more.font = FontSupport.system(size: 9, weight: .medium)
        more.textColor = Theme.textTertiary
        legendStack.addArrangedSubview(more)

        floatingLegendPill.addSubview(legendStack)
        NSLayoutConstraint.activate([
            legendBackdrop.leadingAnchor.constraint(equalTo: floatingLegendPill.leadingAnchor),
            legendBackdrop.trailingAnchor.constraint(equalTo: floatingLegendPill.trailingAnchor),
            legendBackdrop.topAnchor.constraint(equalTo: floatingLegendPill.topAnchor),
            legendBackdrop.bottomAnchor.constraint(equalTo: floatingLegendPill.bottomAnchor),

            legendStack.leadingAnchor.constraint(equalTo: floatingLegendPill.leadingAnchor, constant: 8),
            legendStack.trailingAnchor.constraint(equalTo: floatingLegendPill.trailingAnchor, constant: -8),
            legendStack.centerYAnchor.constraint(equalTo: floatingLegendPill.centerYAnchor)
        ])
    }

    // MARK: - Configuration

    func configure(
        years: [Int],
        activeYear: Int?,
        dailyTotals: [Int: Int64],
        validRange: ClosedRange<Int>,
        selectedDayISO: String?,
        artistName: String?,
        descendingMonths: Bool = true
    ) {
        let sortedInputYears = Array(Set(years)).sorted()
        let perYearTotals = CalendarJournalDataset.yearTotals(
            from: dailyTotals,
            years: sortedInputYears,
            validRange: validRange
        )
        // Exclude years with zero playtime/usage from the infinite timeline and year pill.
        let activeUsageYears = sortedInputYears.filter { (perYearTotals[$0] ?? 0) > 0 }
        var filteredYears = activeUsageYears.isEmpty ? sortedInputYears : activeUsageYears
        if let activeYear, !filteredYears.contains(activeYear), sortedInputYears.contains(activeYear) {
            filteredYears.append(activeYear)
            filteredYears.sort()
        }

        let resolvedTargetYear = activeYear ?? filteredYears.last
        let firstLoad = !hasConfiguredOnce
        let externalYearChanged = hasConfiguredOnce && (resolvedTargetYear != activeYearFilter)
        hasConfiguredOnce = true

        self.availableYears = filteredYears
        self.activeYearFilter = resolvedTargetYear
        self.selectedDayISO = selectedDayISO

        if let artistName, !artistName.isEmpty {
            filterChip.setArtist(artistName)
            filterChip.isHidden = false
        } else {
            filterChip.isHidden = true
        }

        // Reverse-chronological infinite stream across active listening years (most recent at top,
        // scrolling down moves back in time), omitting outside-span and dead multi-year gap months.
        // Skip rebuilding when inputs are unchanged so year selection and scroll animations never stutter.
        let cacheKey = DatasetCacheKey(
            years: filteredYears,
            validRange: validRange,
            artistName: artistName,
            dailyTotals: dailyTotals
        )
        let datasetChanged: Bool
        if cacheKey != lastDatasetCacheKey {
            lastDatasetCacheKey = cacheKey
            let globalScale = CalendarIntensityScale.build(from: dailyTotals, in: validRange)
            let built = CalendarJournalDataset.build(
                years: filteredYears,
                dailyTotals: dailyTotals,
                validRange: validRange,
                artistName: artistName,
                quietStretchThresholdDays: 14,
                scaleOverride: globalScale,
                descendingMonths: true,
                includeOutsideSpanMonths: false,
                trimEmptyGapMonths: true
            )
            datasetChanged = (built != self.dataset)
            self.dataset = built
            monthWheel.setMonths(built.months)
        } else {
            datasetChanged = false
        }

        let isAnimatingChosenYear = (inFlightYearJumpTarget != nil && inFlightYearJumpTarget == resolvedTargetYear)
        if !isAnimatingChosenYear {
            yearPill.configure(years: filteredYears, currentYear: resolvedTargetYear)
        } else {
            yearPill.configure(years: filteredYears, currentYear: yearPill.displayedYear ?? resolvedTargetYear)
        }
        updateFloatingDockVisibilityAndInsets()
        refreshInspectorNeighbors()
        if datasetChanged || firstLoad || !isAnimatingChosenYear {
            syncLayoutAndMetal(force: datasetChanged)
        }
        setInspectorOpen(selectedDayISO != nil)

        if isAnimatingChosenYear {
            inFlightYearJumpTarget = nil
        } else if firstLoad || externalYearChanged {
            cancelScrollAnimation()
            if let iso = selectedDayISO, dataset.day(forISO: iso) != nil {
                scrollToDay(iso: iso)
            } else if let targetYear = resolvedTargetYear {
                scrollToYear(targetYear, animated: false)
            } else {
                scrollTo(y: 0, ingestVelocity: false)
            }
        }
    }

    func setMode(_ newMode: CalendarJournalMode, scrollToMonth: (Int, Int)? = nil) {
        guard mode != newMode else {
            if let target = scrollToMonth {
                self.scrollToMonth(year: target.0, month: target.1)
            }
            return
        }
        let anchorYear = yearPill.displayedYear ?? activeYearFilter ?? availableYears.last
        mode = newMode
        modeControl.selectedSegment = newMode.rawValue
        updateFloatingDockVisibilityAndInsets()
        syncLayoutAndMetal(force: true)
        if let target = scrollToMonth {
            self.scrollToMonth(year: target.0, month: target.1)
        } else if let anchorYear {
            scrollToYear(anchorYear, animated: false)
        } else {
            scrollTo(y: 0, ingestVelocity: false)
        }
    }

    /// Bottom day drawer can only open when a day is selected; passing `true` with no selected day is ignored.
    func setInspectorOpen(_ open: Bool) {
        let resolvedOpen = open && (selectedDayISO != nil)
        guard isInspectorOpen != resolvedOpen else { return }
        isInspectorOpen = resolvedOpen
        inspectorView.isHidden = !resolvedOpen
        if resolvedOpen {
            viewportBottomToContainer?.isActive = false
            viewportBottomToInspector?.isActive = true
        } else {
            viewportBottomToInspector?.isActive = false
            viewportBottomToContainer?.isActive = true
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        syncLayoutAndMetal(force: true)
    }

    /// Clamps and applies a user-dragged height for the bottom day drawer without altering NSWindow size.
    func setInspectorHeight(_ proposedHeight: CGFloat) {
        let maxHeight = max(CalendarDayInspectorView.minHeight, floor(bounds.height * 0.65))
        let clamped = min(maxHeight, max(CalendarDayInspectorView.minHeight, proposedHeight.rounded()))
        guard abs(clamped - preferredInspectorHeight) >= 0.5 || inspectorHeightConstraint?.constant != clamped else { return }
        preferredInspectorHeight = clamped
        inspectorHeightConstraint?.constant = clamped
        needsLayout = true
        layoutSubtreeIfNeeded()
        syncLayoutAndMetal(force: false)
    }

    func updateSelectedDay(_ iso: String?, openInspector: Bool = true) {
        selectedDayISO = iso
        refreshInspectorNeighbors()
        metalView.configure(dataset: dataset, mode: mode, selectedDayISO: iso, width: metalViewWidth())
        if let iso, openInspector {
            setInspectorOpen(true)
            scrollToDay(iso: iso)
        } else if iso == nil {
            setInspectorOpen(false)
            inspectorView.clear()
        }
        updateStickyAndWheel(animatedWheel: false)
    }

    func scrollToYear(_ year: Int, animated: Bool = false) {
        if mode == .yearOverview, let yearHeader = metalView.layoutModel.yearHeaderFrame(forYear: year) {
            let targetY = max(0, yearHeader.minY - 12)
            if animated && !metalView.isMotionReduced && window != nil {
                animateScroll(to: targetY)
            } else {
                cancelScrollAnimation()
                scrollTo(y: targetY, ingestVelocity: false)
            }
            return
        }
        // In reverse-time journal mode, jump to the top (most recent) month of the requested year.
        if let firstMonthOfYear = dataset.months.first(where: { $0.year == year }) {
            scrollToMonth(year: year, month: firstMonthOfYear.month, animated: animated)
        }
    }

    func scrollToMonth(year: Int, month: Int, animated: Bool = false) {
        guard let idx = dataset.monthIndex(year: year, month: month),
              metalView.layoutModel.monthLayouts.indices.contains(idx) else { return }
        let frame = metalView.layoutModel.monthLayouts[idx].frame
        let targetY = max(0, frame.minY - 8)
        if animated && !metalView.isMotionReduced && window != nil {
            animateScroll(to: targetY)
        } else {
            cancelScrollAnimation()
            scrollTo(y: targetY, ingestVelocity: false)
        }
    }

    private func animateScroll(to targetY: CGFloat) {
        let maxY = max(0, documentSpacer.frame.height - scrollView.contentView.bounds.height)
        let clampedTarget = min(max(0, targetY), maxY)
        let startY = scrollView.contentView.bounds.origin.y
        if abs(clampedTarget - startY) < 1.0 {
            cancelScrollAnimation()
            scrollTo(y: clampedTarget, ingestVelocity: false)
            return
        }
        cancelScrollAnimation()
        scrollAnimStartY = startY
        scrollAnimTargetY = clampedTarget
        scrollAnimStartTime = CACurrentMediaTime()
        let distance = abs(clampedTarget - startY)
        scrollAnimDuration = min(0.36, max(0.18, Double(distance) / 3400.0 + 0.15))
        // Immediately advance the first frame so movement starts on the exact click/selection frame (0ms delay).
        let initialT = min(1.0, (1.0 / 120.0) / max(0.001, scrollAnimDuration))
        let initialEased = 1.0 - pow(1.0 - initialT, 3.0)
        scrollTo(y: startY + (clampedTarget - startY) * CGFloat(initialEased), ingestVelocity: true)

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stepScrollAnimation()
            }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        scrollAnimationTimer = timer
    }

    private func stepScrollAnimation() {
        let elapsed = CACurrentMediaTime() - scrollAnimStartTime
        let progress = min(1.0, max(0.0, elapsed / max(0.001, scrollAnimDuration)))
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        let nextY = scrollAnimStartY + (scrollAnimTargetY - scrollAnimStartY) * CGFloat(eased)
        scrollTo(y: nextY, ingestVelocity: true)
        if progress >= 1.0 {
            cancelScrollAnimation()
        }
    }

    private func cancelScrollAnimation() {
        scrollAnimationTimer?.invalidate()
        scrollAnimationTimer = nil
    }

    func scrollToDay(iso: String) {
        guard let civil = CivilDate.parseISO(iso),
              let rect = metalView.layoutModel.dayRect(forDayNumber: civil.dayNumber, in: dataset) else { return }
        revealDocRect(rect.insetBy(dx: 0, dy: -32))
    }

    func revealDocRect(_ docRect: CGRect) {
        let clipH = scrollView.contentView.bounds.height
        let currentY = scrollView.contentView.bounds.origin.y
        let stickyOffset = mode == .journal ? metalView.layoutModel.stickyHeaderHeight : 0
        if docRect.minY < currentY + stickyOffset {
            scrollTo(y: max(0, docRect.minY - stickyOffset), ingestVelocity: false)
        } else if docRect.maxY > currentY + clipH {
            scrollTo(y: max(0, docRect.maxY - clipH), ingestVelocity: false)
        }
    }

    func scrollTo(y: CGFloat, ingestVelocity: Bool) {
        let maxY = max(0, documentSpacer.frame.height - scrollView.contentView.bounds.height)
        let clamped = min(max(0, y), maxY)
        scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        metalView.setScrollOffset(clamped, ingestVelocity: ingestVelocity)
        updateStickyAndWheel(animatedWheel: ingestVelocity)
    }

    override func layout() {
        super.layout()
        if isInspectorOpen && bounds.height > 0 {
            let maxAllowed = max(CalendarDayInspectorView.minHeight, floor(bounds.height * 0.65))
            if preferredInspectorHeight > maxAllowed {
                preferredInspectorHeight = maxAllowed
                inspectorHeightConstraint?.constant = maxAllowed
            }
        }
        let w = metalViewWidth()
        if abs(w - lastViewportWidth) >= 0.5 {
            lastViewportWidth = w
            syncLayoutAndMetal(force: false)
        }
    }

    private func metalViewWidth() -> CGFloat {
        let w = metalView.bounds.width
        return w > 0 ? w : max(0, bounds.width)
    }

    private func syncLayoutAndMetal(force: Bool) {
        let w = metalViewWidth()
        guard w > 0 else { return }
        metalView.configure(dataset: dataset, mode: mode, selectedDayISO: selectedDayISO, width: w)
        let docH = max(scrollView.contentView.bounds.height, metalView.layoutModel.contentHeight)
        documentSpacer.frame = NSRect(x: 0, y: 0, width: w, height: docH)
        let maxY = max(0, docH - scrollView.contentView.bounds.height)
        let clamped = min(max(0, scrollView.contentView.bounds.origin.y), maxY)
        if abs(clamped - scrollView.contentView.bounds.origin.y) > 0.5 {
            scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        metalView.setScrollOffset(clamped, ingestVelocity: false)
        updateStickyAndWheel(animatedWheel: false)
    }

    private func refreshInspectorNeighbors() {
        guard let iso = selectedDayISO else {
            inspectorView.updateActiveDayNeighbors(previousISO: nil, nextISO: nil)
            return
        }
        let prev = dataset.adjacentActiveDayISO(from: iso, direction: -1)
        let next = dataset.adjacentActiveDayISO(from: iso, direction: 1)
        inspectorView.updateActiveDayNeighbors(previousISO: prev, nextISO: next)
    }

    private func handleInspectorStepDay(_ delta: Int) {
        // Because the infinite dataset already holds every active year, stepping across year boundaries
        // scrolls seamlessly without needing to reload or filter out other years.
        onStepDay?(delta)
    }

    private func updateFloatingDockVisibilityAndInsets() {
        let hasData = !dataset.months.isEmpty
        yearPill.isHidden = !hasData
        monthWheel.isHidden = !hasData || (mode != .journal)
        metalView.layoutLeadingInset = 0
        metalView.layoutTrailingInset = hasData
            ? (Self.floatingRightMargin + CalendarMonthWheelView.capsuleWidth + Self.floatingControlClearance)
            : 0
    }

    private func jumpToYearFromPill(_ year: Int) {
        activeYearFilter = year
        inFlightYearJumpTarget = year
        yearPill.updateCurrentYear(year)
        // Fire the scroll animation immediately before notifying host controller so NSMenu close + render never stalls it.
        scrollToYear(year, animated: true)
        if let onSelectYear {
            DispatchQueue.main.async { [weak self] in
                guard self != nil else { return }
                onSelectYear(year)
            }
        }
    }

    private func jumpToMonthIndexFromWheel(_ idx: Int) {
        guard dataset.months.indices.contains(idx) else { return }
        let target = dataset.months[idx]
        if mode == .yearOverview {
            setMode(.journal, scrollToMonth: (target.year, target.month))
        } else {
            scrollToMonth(year: target.year, month: target.month, animated: true)
        }
    }

    private func updateStickyAndWheel(animatedWheel: Bool) {
        let scrollY = scrollView.contentView.bounds.origin.y
        let viewportH = max(1, scrollView.contentView.bounds.height)

        // Update fixed-center infinite month wheel and top year pill from current scroll position.
        if let idx = metalView.layoutModel.activeMonthIndex(forScrollY: scrollY, viewportHeight: viewportH),
           dataset.months.indices.contains(idx) {
            activeMonthIndexValue = idx
            let month = dataset.months[idx]
            yearPill.updateCurrentYear(month.year)
            monthWheel.selectMonthIndex(idx, animated: animatedWheel, reducedMotion: metalView.isMotionReduced)
        } else {
            activeMonthIndexValue = nil
            monthWheel.selectMonthIndex(nil, animated: false, reducedMotion: metalView.isMotionReduced)
        }

        guard mode == .journal,
              let state = metalView.layoutModel.stickyHeader(forScrollY: scrollY),
              dataset.months.indices.contains(state.monthIndex),
              metalView.layoutModel.monthLayouts.indices.contains(state.monthIndex) else {
            stickyHeader.isHidden = true
            return
        }
        let month = dataset.months[state.monthIndex]
        let mLayout = metalView.layoutModel.monthLayouts[state.monthIndex]
        stickyHeader.update(
            month: month,
            thresholdDays: dataset.quietStretchThresholdDays,
            animateTransition: !metalView.isMotionReduced
        )
        stickyLeadingConstraint?.constant = mLayout.headerFrame.minX
        stickyWidthConstraint?.constant = mLayout.headerFrame.width
        stickyHeightConstraint?.constant = metalView.layoutModel.stickyHeaderHeight
        stickyTopConstraint?.constant = state.yOffset
        stickyHeader.isHidden = false
    }

    func refreshAppearance() {
        setLayerBackground(Theme.canvas)
        topBar.setLayerBackground(Theme.canvas)
        yearPill.refreshAppearance()
        monthWheel.refreshAppearance()
        legendBackdrop.refreshSurface()
        titleLabel.textColor = Theme.textPrimary
        hoverLabel.textColor = Theme.textSecondary
        let colors = Theme.calendarLegendColors
        for (idx, dot) in legendSwatches.enumerated() where colors.indices.contains(idx) {
            dot.layer?.backgroundColor = colors[idx].cgColor
        }
        stickyHeader.refreshAppearance()
        metalView.refreshAppearance()
        inspectorView.refreshAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    // MARK: - Actions

    @objc private func scrollBoundsDidChange(_ notification: Notification) {
        let y = scrollView.contentView.bounds.origin.y
        metalView.setScrollOffset(y, ingestVelocity: true)
        updateStickyAndWheel(animatedWheel: true)
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        guard let next = CalendarJournalMode(rawValue: sender.selectedSegment) else { return }
        setMode(next)
    }

    @objc private func clearArtistPressed() {
        onClearArtistFilter?()
    }
}
