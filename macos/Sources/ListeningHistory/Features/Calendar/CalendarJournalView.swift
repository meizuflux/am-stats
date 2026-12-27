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
/// Continuously interpolates brightness and subtle emphasis from exact subpixel distance to the center box,
/// and smoothly highlights / restores on pointer hover.
@MainActor
private final class CalendarMonthWheelSlot: NSControl {
    private static let centerFont = FontSupport.system(size: 11.2, weight: .semibold)
    private static let activeFont = FontSupport.system(size: 10.6, weight: .medium)
    private static let outerFont = FontSupport.system(size: 10.2, weight: .regular)

    private let label = NSTextField(labelWithString: "")
    private var monthIndex: Int?
    private var isCenterSlot = false
    private var isHovered = false
    private var baseTextAlpha: CGFloat = 0.5
    private var onClick: ((Int) -> Void)?
    private var onHoverChange: ((Int?, Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(
        onClick: @escaping (Int) -> Void,
        onHoverChange: @escaping (Int?, Bool) -> Void
    ) {
        self.onClick = onClick
        self.onHoverChange = onHoverChange
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.font = Self.activeFont
        label.wantsLayer = true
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

    func configure(
        monthIndex: Int?,
        text: String,
        tooltip: String?,
        continuousDistance: CGFloat,
        hasListening: Bool,
        reducedMotion: Bool
    ) {
        let wasEmpty = (self.monthIndex == nil)
        self.monthIndex = monthIndex
        self.isCenterSlot = (continuousDistance < 0.35)
        let shouldHide = (monthIndex == nil)
        if isHidden != shouldHide {
            isHidden = shouldHide
        }
        if shouldHide {
            if isHovered {
                isHovered = false
                layer?.backgroundColor = NSColor.clear.cgColor
            }
            if !label.stringValue.isEmpty { label.stringValue = "" }
            return
        }

        if label.stringValue != text {
            label.stringValue = text
        }
        if toolTip != tooltip {
            toolTip = tooltip
            setAccessibilityLabel(tooltip ?? text)
        }
        setAccessibilitySelected(isCenterSlot)

        // Smooth continuous visual falloff from exact distance to the fixed center box.
        let d = max(0, continuousDistance)
        let targetFont: NSFont
        if d < 0.45 {
            targetFont = Self.centerFont
        } else if d < 2.2 {
            targetFont = Self.activeFont
        } else {
            targetFont = Self.outerFont
        }
        if label.font != targetFont {
            label.font = targetFont
        }

        // Smooth exponential brightness curve: 1.0 at center, gracefully tapering to ~0.22 at slot 6.
        let activeAlpha = max(0.16, min(1.0, exp(-d * 0.24)))
        let emptyAlpha = max(0.10, min(1.0, 0.10 + 0.90 * exp(-d * 0.62) * (d < 0.5 ? 1.0 : 0.48)))
        baseTextAlpha = hasListening ? activeAlpha : (d < 0.45 ? 0.96 : emptyAlpha)

        if !reducedMotion, let labelLayer = label.layer {
            let centerFocus = max(0, 1.0 - min(1.0, d / 3.0))
            let scale = 0.94 + 0.06 * centerFocus
            labelLayer.transform = CATransform3DMakeScale(scale, scale, 1.0)
        } else {
            label.layer?.transform = CATransform3DIdentity
        }

        if isCenterSlot && isHovered {
            isHovered = false
        }
        applyInteractiveVisuals(animated: !wasEmpty && !reducedMotion)
    }

    private func applyInteractiveVisuals(animated: Bool) {
        let showHover = isHovered && !isCenterSlot && monthIndex != nil
        let targetAlpha = showHover ? 0.96 : baseTextAlpha
        label.textColor = NSColor(white: 1.0, alpha: targetAlpha)

        let targetBg = showHover
            ? Theme.surfaceHover.withAlphaComponent(0.62).cgColor
            : NSColor.clear.cgColor
        if animated {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            layer?.backgroundColor = targetBg
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = targetBg
            CATransaction.commit()
        }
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
        guard let idx = monthIndex, !isCenterSlot else { return }
        isHovered = true
        applyInteractiveVisuals(animated: true)
        onHoverChange?(idx, true)
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        let idx = monthIndex
        isHovered = false
        applyInteractiveVisuals(animated: true)
        onHoverChange?(idx, false)
    }

    override func mouseDown(with event: NSEvent) {
        if let monthIndex {
            onClick?(monthIndex)
        }
    }
}

/// Fixed-center 12-month infinite wheel driven by a display-synced spring (`CADisplayLink`).
/// The target is always a discrete integer month (zero intermediate resting states), while the
/// month track rolls smoothly with continuous subpixel opacity/scale and soft top/bottom edge fade.
@MainActor
private final class CalendarMonthWheelView: NSView {
    static let visibleTopRadius = 5     // 5 above + center + 6 below = 12 visible months
    static let visibleBottomRadius = 6
    static let overscanTopRadius = 7
    static let overscanBottomRadius = 8
    static let slotHeight: CGFloat = 20
    static let verticalPadding: CGFloat = 6
    static let capsuleWidth: CGFloat = 74
    static var visibleSlotTotal: Int { visibleTopRadius + 1 + visibleBottomRadius }
    static var capsuleHeight: CGFloat {
        CGFloat(visibleSlotTotal) * slotHeight + verticalPadding * 2
    }

    var onSelectMonthIndex: ((Int) -> Void)?
    var onHoverMonthIndex: ((Int?) -> Void)?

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
    private let trackMaskLayer = CAGradientLayer()
    private var slots: [(offset: Int, view: CalendarMonthWheelSlot)] = []

    private var months: [CalendarJournalMonth] = []
    private(set) var currentIndex: Int?
    private var renderedIndex: CGFloat = 0
    private var targetIndex: CGFloat = 0
    private var springVelocity: CGFloat = 0
    private var lastStepTimestamp: TimeInterval = 0
    private var motionReduced = false
    nonisolated(unsafe) private var wheelDisplayLink: CADisplayLink?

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

        let maskedTrackHost = FlippedView(frame: NSRect(x: 0, y: 0, width: Self.capsuleWidth, height: Self.capsuleHeight))
        maskedTrackHost.wantsLayer = true
        // Soft vertical fade mask so months melt gracefully into the top/bottom glass edges.
        trackMaskLayer.frame = maskedTrackHost.bounds
        trackMaskLayer.colors = [
            NSColor(white: 1, alpha: 0.0).cgColor,
            NSColor(white: 1, alpha: 0.85).cgColor,
            NSColor(white: 1, alpha: 1.0).cgColor,
            NSColor(white: 1, alpha: 1.0).cgColor,
            NSColor(white: 1, alpha: 0.85).cgColor,
            NSColor(white: 1, alpha: 0.0).cgColor
        ]
        trackMaskLayer.locations = [0.0, 0.10, 0.20, 0.80, 0.90, 1.0]
        trackMaskLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        trackMaskLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        maskedTrackHost.layer?.mask = trackMaskLayer
        clipContainer.addSubview(maskedTrackHost)

        wheelTrack.wantsLayer = true
        wheelTrack.frame = NSRect(x: 0, y: 0, width: Self.capsuleWidth, height: Self.capsuleHeight)
        maskedTrackHost.addSubview(wheelTrack)

        for offset in (-Self.overscanTopRadius)...Self.overscanBottomRadius {
            let slot = CalendarMonthWheelSlot(
                onClick: { [weak self] idx in
                    self?.onSelectMonthIndex?(idx)
                },
                onHoverChange: { [weak self] idx, entered in
                    self?.onHoverMonthIndex?(entered ? idx : nil)
                }
            )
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

    deinit {
        wheelDisplayLink?.invalidate()
        wheelDisplayLink = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopWheelDisplayLink()
        }
    }

    func setMonths(_ newMonths: [CalendarJournalMonth]) {
        months = newMonths
        if let currentIndex, !months.indices.contains(currentIndex) {
            self.currentIndex = nil
            stopWheelDisplayLink()
        }
    }

    func selectMonthIndex(_ index: Int?, animated: Bool, reducedMotion: Bool) {
        motionReduced = reducedMotion
        guard let index, months.indices.contains(index) else {
            currentIndex = nil
            stopWheelDisplayLink()
            for slot in slots {
                slot.view.configure(monthIndex: nil, text: "", tooltip: nil, continuousDistance: 10, hasListening: false, reducedMotion: reducedMotion)
            }
            return
        }

        let previous = currentIndex
        currentIndex = index
        targetIndex = CGFloat(index)

        if previous == nil || !animated || reducedMotion || window == nil {
            stopWheelDisplayLink()
            renderedIndex = targetIndex
            springVelocity = 0
            applyRenderedPosition()
            return
        }

        // Keep long multi-year jumps crisp and legible by capping unrolled visual lag to 7 slots.
        let delta = targetIndex - renderedIndex
        if abs(delta) > 7.0 {
            renderedIndex = targetIndex - (delta > 0 ? 7.0 : -7.0)
        }
        startWheelDisplayLinkIfNeeded()
    }

    private func startWheelDisplayLinkIfNeeded() {
        guard wheelDisplayLink == nil, window != nil else { return }
        lastStepTimestamp = CACurrentMediaTime()
        let link = displayLink(target: self, selector: #selector(handleWheelDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        wheelDisplayLink = link
    }

    private func stopWheelDisplayLink() {
        wheelDisplayLink?.invalidate()
        wheelDisplayLink = nil
    }

    @objc private func handleWheelDisplayLink(_ link: CADisplayLink) {
        let now = link.targetTimestamp > 0 ? link.targetTimestamp : CACurrentMediaTime()
        let rawDt = max(1.0 / 240.0, min(1.0 / 30.0, now - lastStepTimestamp))
        lastStepTimestamp = now

        // Sub-stepped second-order spring (zeta ~ 0.75) for smooth roll + clean gentle settle onto exact integer slot.
        let stiffness: CGFloat = 340
        let damping: CGFloat = 28
        let subSteps = 2
        let dt = CGFloat(rawDt) / CGFloat(subSteps)
        for _ in 0..<subSteps {
            let displacement = targetIndex - renderedIndex
            let accel = displacement * stiffness - springVelocity * damping
            springVelocity += accel * dt
            renderedIndex += springVelocity * dt
        }

        if abs(targetIndex - renderedIndex) < 0.002 && abs(springVelocity) < 0.015 {
            renderedIndex = targetIndex
            springVelocity = 0
            stopWheelDisplayLink()
        }
        applyRenderedPosition()
    }

    private func applyRenderedPosition() {
        let baseIdx = Int(renderedIndex.rounded())
        let fractional = renderedIndex - CGFloat(baseIdx) // -0.5 ... +0.5

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wheelTrack.layer?.transform = CATransform3DMakeTranslation(0, -fractional * Self.slotHeight, 0)
        CATransaction.commit()

        for slot in slots {
            let targetIdx = baseIdx + slot.offset
            let distFromCenter = abs(CGFloat(slot.offset) - fractional)
            if months.indices.contains(targetIdx) {
                let m = months[targetIdx]
                slot.view.configure(
                    monthIndex: targetIdx,
                    text: m.shortTitle,
                    tooltip: m.title,
                    continuousDistance: distFromCenter,
                    hasListening: m.totalMilliseconds > 0,
                    reducedMotion: motionReduced
                )
            } else {
                slot.view.configure(
                    monthIndex: nil,
                    text: "",
                    tooltip: nil,
                    continuousDistance: distFromCenter,
                    hasListening: false,
                    reducedMotion: motionReduced
                )
            }
        }
    }

    func refreshAppearance() {
        backdrop.refreshSurface()
        centerHighlightBox.layer?.backgroundColor = Theme.sidebarActive.cgColor
    }
}

/// Calendar destination (`years` route):
/// - Full-width reverse-chronological infinite-scroll virtualized Metal journal across all active listening years
/// - Right-hand floating controls: `2026 ⌄` year dropdown pill directly above a fixed-center 12-month infinite wheel,
///   plus a compact bottom-right `Less … More` intensity legend pill
/// - Pinned sticky month header bar synced to scroll offset
/// - Resizable bottom-docked `CalendarDayInspectorView` drawer (only opens when a day is selected)
@MainActor
final class CalendarJournalView: NSView {
    static let floatingRightMargin: CGFloat = 16
    static let floatingControlClearance: CGFloat = 16
    static let yearPillHeight: CGFloat = 30

    // Public callbacks wired by DashboardWindowController
    var onSelectYear: ((Int) -> Void)?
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
    private let filterChip = FilterChipButton()

    // Right-hand floating navigation stack: [ 2026 ⌄ ] above fixed-center 12-month infinite wheel + bottom-right legend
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

    // Subtle bottom-left floating Liquid Glass hover readout pill (hidden when empty)
    private let floatingHoverPill = NSView()
    private let hoverBackdrop = LiquidGlassSurfaceView(configuration: .init(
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
    private let hoverLabel = NSTextField(labelWithString: "")

    // Display-synced smooth scroll animation (clicking a month on the wheel or switching years)
    nonisolated(unsafe) private var scrollDisplayLink: CADisplayLink?
    private var scrollAnimStartY: CGFloat = 0
    private var scrollAnimTargetY: CGFloat = 0
    private var scrollAnimStartTime: TimeInterval = 0
    private var scrollAnimDuration: TimeInterval = 0.34
    private var isProgrammaticScroll = false
    private var pendingYearCommitAfterScroll: Int?

    // Layout constraints for resizable bottom-docked day drawer
    private var inspectorHeightConstraint: NSLayoutConstraint?
    private var preferredInspectorHeight: CGFloat = CalendarDayInspectorView.defaultHeight
    private var viewportBottomToContainer: NSLayoutConstraint?
    private var viewportBottomToInspector: NSLayoutConstraint?
    private var stickyTopConstraint: NSLayoutConstraint?
    private var stickyLeadingConstraint: NSLayoutConstraint?
    private var stickyWidthConstraint: NSLayoutConstraint?
    private var stickyHeightConstraint: NSLayoutConstraint?
    private var lastViewportSize: CGSize = .zero

    // State
    private struct DatasetCacheKey: Equatable {
        let years: [Int]
        let validRange: ClosedRange<Int>
        let artistName: String?
        let dailyTotals: [Int: Int64]
    }
    private(set) var dataset: CalendarJournalDataset = .empty
    private(set) var availableYears: [Int] = []
    private(set) var activeYearFilter: Int?
    private(set) var selectedDayISO: String?
    private(set) var isInspectorOpen = false
    private var hasConfiguredOnce = false
    private var lastDatasetCacheKey: DatasetCacheKey?
    private var activeMonthIndexValue: Int?
    private var inspectorDragGrabOffsetY: CGFloat = 6

    // Diagnostics / test hooks
    var stickyHeaderMonthTitle: String? {
        stickyHeader.isHidden ? nil : stickyHeader.displayedTitle
    }
    var isStickyHeaderVisible: Bool { !stickyHeader.isHidden }
    var currentScrollY: CGFloat { scrollView.contentView.bounds.origin.y }
    var yearOptionCount: Int { yearPill.optionCount }
    var displayedYear: Int? { yearPill.displayedYear }
    var displayedActiveMonth: Int? {
        guard let idx = activeMonthIndexValue, dataset.months.indices.contains(idx) else { return nil }
        return dataset.months[idx].month
    }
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
    var floatingHoverPillFrame: NSRect { floatingHoverPill.frame }
    var isHoverPillVisible: Bool { !floatingHoverPill.isHidden }
    var hoverReadoutText: String { hoverLabel.stringValue }
    var isFilterChipVisible: Bool { !filterChip.isHidden }
    var filterChipFrame: NSRect { filterChip.frame }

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
        scrollDisplayLink?.invalidate()
        scrollDisplayLink = nil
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

        buildFloatingControls()

        filterChip.target = self
        filterChip.action = #selector(clearArtistPressed)
        filterChip.isHidden = true
        filterChip.translatesAutoresizingMaskIntoConstraints = false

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
            self?.onSelectMonth?(year, month)
        }
        metalView.onHoverText = { [weak self] text in
            self?.updateHoverReadout(text)
        }
        metalView.onEscape = { [weak self] in
            self?.onEscape?()
        }
        metalView.onRequestRevealDocRect = { [weak self] docRect in
            self?.revealDocRect(docRect)
        }
        metalView.onLayoutDidChange = { [weak self] in
            self?.syncDocumentSpacerToMetalLayout()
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
        viewportContainer.addSubview(filterChip)
        viewportContainer.addSubview(rightDockStack)
        viewportContainer.addSubview(floatingHoverPill)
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
            viewportContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewportContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewportContainer.topAnchor.constraint(equalTo: topAnchor),
            bottomToContainer,

            filterChip.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor, constant: 24),
            filterChip.topAnchor.constraint(equalTo: viewportContainer.topAnchor, constant: 10),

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

            floatingHoverPill.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor, constant: Self.floatingRightMargin),
            floatingHoverPill.bottomAnchor.constraint(equalTo: floatingLegendPill.bottomAnchor),
            floatingHoverPill.heightAnchor.constraint(equalToConstant: 26),
            floatingHoverPill.trailingAnchor.constraint(lessThanOrEqualTo: floatingLegendPill.leadingAnchor, constant: -12),

            inspectorView.leadingAnchor.constraint(equalTo: leadingAnchor),
            inspectorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspectorView.bottomAnchor.constraint(equalTo: bottomAnchor),
            inspHeight
        ])

        refreshAppearance()
    }

    override func scrollWheel(with event: NSEvent) {
        pendingYearCommitAfterScroll = nil
        cancelScrollAnimation()
        let local = convert(event.locationInWindow, from: nil)
        if !inspectorView.isHidden && inspectorView.frame.contains(local) {
            super.scrollWheel(with: event)
            return
        }
        // Scrolling anywhere over the calendar or right-hand wheel rolls the infinite calendar smoothly.
        scrollView.scrollWheel(with: event)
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
        monthWheel.onHoverMonthIndex = { [weak self] idx in
            guard let self else { return }
            if let idx, self.dataset.months.indices.contains(idx) {
                let m = self.dataset.months[idx]
                let summary = m.totalMilliseconds > 0
                    ? "\(m.title) · \(FormatSupport.formatDuration(milliseconds: m.totalMilliseconds)) · \(m.activeDays)d"
                    : "\(m.title) · No data"
                self.updateHoverReadout(summary)
            } else {
                self.updateHoverReadout(nil)
            }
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

        // Bottom-left floating Liquid Glass hover readout pill aligned with the legend pill (hidden at rest).
        floatingHoverPill.translatesAutoresizingMaskIntoConstraints = false
        floatingHoverPill.wantsLayer = true
        floatingHoverPill.layer?.masksToBounds = false
        floatingHoverPill.layer?.shadowColor = Theme.cardShadowColor.cgColor
        floatingHoverPill.layer?.shadowOpacity = 0.22
        floatingHoverPill.layer?.shadowRadius = 10
        floatingHoverPill.layer?.shadowOffset = CGSize(width: 0, height: -2)
        floatingHoverPill.isHidden = true

        hoverBackdrop.translatesAutoresizingMaskIntoConstraints = false
        floatingHoverPill.addSubview(hoverBackdrop)

        hoverLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        hoverLabel.textColor = Theme.textSecondary
        hoverLabel.lineBreakMode = .byTruncatingTail
        hoverLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hoverLabel.setAccessibilityRole(.staticText)
        hoverLabel.translatesAutoresizingMaskIntoConstraints = false
        floatingHoverPill.addSubview(hoverLabel)

        NSLayoutConstraint.activate([
            hoverBackdrop.leadingAnchor.constraint(equalTo: floatingHoverPill.leadingAnchor),
            hoverBackdrop.trailingAnchor.constraint(equalTo: floatingHoverPill.trailingAnchor),
            hoverBackdrop.topAnchor.constraint(equalTo: floatingHoverPill.topAnchor),
            hoverBackdrop.bottomAnchor.constraint(equalTo: floatingHoverPill.bottomAnchor),

            hoverLabel.leadingAnchor.constraint(equalTo: floatingHoverPill.leadingAnchor, constant: 10),
            hoverLabel.trailingAnchor.constraint(equalTo: floatingHoverPill.trailingAnchor, constant: -10),
            hoverLabel.centerYAnchor.constraint(equalTo: floatingHoverPill.centerYAnchor)
        ])
    }

    private func updateHoverReadout(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            hoverLabel.stringValue = ""
            hoverLabel.toolTip = nil
            hoverLabel.setAccessibilityLabel(nil)
            floatingHoverPill.isHidden = true
        } else {
            hoverLabel.stringValue = trimmed
            hoverLabel.toolTip = trimmed
            hoverLabel.setAccessibilityLabel(trimmed)
            floatingHoverPill.isHidden = false
        }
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
        let selectionChanged = (selectedDayISO != self.selectedDayISO)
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

        yearPill.configure(years: filteredYears, currentYear: yearPill.displayedYear ?? resolvedTargetYear)
        updateFloatingDockVisibilityAndInsets()
        refreshInspectorNeighbors()
        if datasetChanged || firstLoad || selectionChanged || externalYearChanged {
            syncLayoutAndMetal(force: datasetChanged)
        }
        setInspectorOpen(selectedDayISO != nil)

        if firstLoad || externalYearChanged {
            pendingYearCommitAfterScroll = nil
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
        metalView.configure(dataset: dataset, selectedDayISO: iso, width: metalViewWidth())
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
        // In the reverse-time journal, jump to the top (most recent) month of the requested year.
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
            commitPendingYearSelectionIfNeeded()
            return
        }
        cancelScrollAnimation()
        scrollAnimStartY = startY
        scrollAnimTargetY = clampedTarget
        scrollAnimStartTime = CACurrentMediaTime()
        let distance = abs(clampedTarget - startY)
        // Smooth distance-adaptive duration (0.26s for nearby months up to 0.50s for multi-year leaps).
        scrollAnimDuration = min(0.50, max(0.26, 0.20 + Double(sqrt(distance)) * 0.0034))

        let link = displayLink(target: self, selector: #selector(handleScrollDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        scrollDisplayLink = link

        // Immediately advance the initial step on click frame so motion begins with 0ms perceived latency.
        stepScrollAnimation(at: scrollAnimStartTime + (1.0 / 120.0))
    }

    @objc private func handleScrollDisplayLink(_ link: CADisplayLink) {
        let now = link.targetTimestamp > 0 ? link.targetTimestamp : CACurrentMediaTime()
        stepScrollAnimation(at: now)
    }

    private func stepScrollAnimation(at now: TimeInterval) {
        let elapsed = max(0, now - scrollAnimStartTime)
        let progress = min(1.0, elapsed / max(0.001, scrollAnimDuration))
        // Silky quartic ease-out: immediate responsive launch with feather-soft deceleration into place.
        let inv = 1.0 - progress
        let eased = 1.0 - inv * inv * inv * inv
        let nextY = scrollAnimStartY + (scrollAnimTargetY - scrollAnimStartY) * CGFloat(eased)
        let finished = progress >= 1.0
        scrollTo(
            y: finished ? scrollAnimTargetY : nextY,
            ingestVelocity: !finished,
            deferAccessibility: !finished
        )
        if finished {
            cancelScrollAnimation()
            metalView.flushAccessibility()
            commitPendingYearSelectionIfNeeded()
        }
    }

    private func cancelScrollAnimation() {
        scrollDisplayLink?.invalidate()
        scrollDisplayLink = nil
    }

    private func commitPendingYearSelectionIfNeeded() {
        guard let year = pendingYearCommitAfterScroll else { return }
        pendingYearCommitAfterScroll = nil
        onSelectYear?(year)
    }

    func scrollToDay(iso: String) {
        guard let civil = CivilDate.parseISO(iso),
              let rect = metalView.layoutModel.dayRect(forDayNumber: civil.dayNumber, in: dataset) else { return }
        revealDocRect(rect.insetBy(dx: 0, dy: -32))
    }

    func revealDocRect(_ docRect: CGRect) {
        let clipH = scrollView.contentView.bounds.height
        let currentY = scrollView.contentView.bounds.origin.y
        let stickyOffset = metalView.layoutModel.stickyHeaderHeight
        if docRect.minY < currentY + stickyOffset {
            scrollTo(y: max(0, docRect.minY - stickyOffset), ingestVelocity: false)
        } else if docRect.maxY > currentY + clipH {
            scrollTo(y: max(0, docRect.maxY - clipH), ingestVelocity: false)
        }
    }

    func scrollTo(y: CGFloat, ingestVelocity: Bool, deferAccessibility: Bool = false) {
        let maxY = max(0, documentSpacer.frame.height - scrollView.contentView.bounds.height)
        let clamped = min(max(0, y), maxY)
        isProgrammaticScroll = true
        scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        isProgrammaticScroll = false
        metalView.setScrollOffset(clamped, ingestVelocity: ingestVelocity, deferAccessibility: deferAccessibility)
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
        let size = CGSize(width: metalViewWidth(), height: viewportContainer.bounds.height > 0 ? viewportContainer.bounds.height : bounds.height)
        if abs(size.width - lastViewportSize.width) >= 0.5 || abs(size.height - lastViewportSize.height) >= 0.5 {
            lastViewportSize = size
            syncLayoutAndMetal(force: false)
        } else {
            syncDocumentSpacerToMetalLayout()
        }
    }

    private func metalViewWidth() -> CGFloat {
        // Prefer CalendarJournalView / viewportContainer width so resize passes immediately use the
        // new width even before child metalView.layout() has finished updating metalView.bounds.
        if viewportContainer.bounds.width > 0 {
            return viewportContainer.bounds.width
        }
        if bounds.width > 0 {
            return bounds.width
        }
        return max(0, metalView.bounds.width)
    }

    private func syncDocumentSpacerToMetalLayout() {
        let w = metalView.layoutModel.contentWidth > 0 ? metalView.layoutModel.contentWidth : metalViewWidth()
        guard w > 0 else { return }
        let clipH = scrollView.contentView.bounds.height > 0
            ? scrollView.contentView.bounds.height
            : max(0, viewportContainer.bounds.height)
        let docH = max(clipH, metalView.layoutModel.contentHeight)
        let sizeChanged = abs(documentSpacer.frame.width - w) >= 0.5 || abs(documentSpacer.frame.height - docH) >= 0.5
        if sizeChanged {
            documentSpacer.frame = NSRect(x: 0, y: 0, width: w, height: docH)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        let maxY = max(0, docH - clipH)
        let clamped = min(max(0, scrollView.contentView.bounds.origin.y), maxY)
        if abs(clamped - scrollView.contentView.bounds.origin.y) > 0.5 {
            isProgrammaticScroll = true
            scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false
        }
        if sizeChanged || abs(clamped - metalView.scrollOffsetY) > 0.5 {
            metalView.setScrollOffset(clamped, ingestVelocity: false)
            updateStickyAndWheel(animatedWheel: false)
        }
    }

    private func syncLayoutAndMetal(force: Bool) {
        let w = metalViewWidth()
        guard w > 0 else { return }
        lastViewportSize = CGSize(width: w, height: viewportContainer.bounds.height > 0 ? viewportContainer.bounds.height : bounds.height)
        metalView.configure(dataset: dataset, selectedDayISO: selectedDayISO, width: w)
        if force {
            metalView.recomputeLayout(force: true, widthOverride: w)
        }
        let clipH = scrollView.contentView.bounds.height > 0
            ? scrollView.contentView.bounds.height
            : max(0, viewportContainer.bounds.height)
        let docH = max(clipH, metalView.layoutModel.contentHeight)
        documentSpacer.frame = NSRect(x: 0, y: 0, width: w, height: docH)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let maxY = max(0, docH - clipH)
        let clamped = min(max(0, scrollView.contentView.bounds.origin.y), maxY)
        if abs(clamped - scrollView.contentView.bounds.origin.y) > 0.5 {
            isProgrammaticScroll = true
            scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false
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
        monthWheel.isHidden = !hasData
        metalView.layoutLeadingInset = 0
        metalView.layoutTrailingInset = hasData
            ? (Self.floatingRightMargin + CalendarMonthWheelView.capsuleWidth + Self.floatingControlClearance)
            : 0
    }

    private func jumpToYearFromPill(_ year: Int) {
        activeYearFilter = year
        yearPill.updateCurrentYear(year)
        // Defer host controller period commit & session persistence until AFTER the display-synced
        // scroll animation lands, eliminating all mid-flight main-thread stalls.
        pendingYearCommitAfterScroll = year
        scrollToYear(year, animated: true)
        if scrollDisplayLink == nil {
            commitPendingYearSelectionIfNeeded()
        }
    }

    private func jumpToMonthIndexFromWheel(_ idx: Int) {
        guard dataset.months.indices.contains(idx) else { return }
        pendingYearCommitAfterScroll = nil
        let target = dataset.months[idx]
        scrollToMonth(year: target.year, month: target.month, animated: true)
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

        guard let state = metalView.layoutModel.stickyHeader(forScrollY: scrollY),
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
        yearPill.refreshAppearance()
        monthWheel.refreshAppearance()
        legendBackdrop.refreshSurface()
        hoverBackdrop.refreshSurface()
        hoverLabel.textColor = Theme.textSecondary
        floatingLegendPill.layer?.shadowColor = Theme.cardShadowColor.cgColor
        floatingHoverPill.layer?.shadowColor = Theme.cardShadowColor.cgColor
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
        guard !isProgrammaticScroll else { return }
        let y = scrollView.contentView.bounds.origin.y
        metalView.setScrollOffset(y, ingestVelocity: true)
        updateStickyAndWheel(animatedWheel: true)
    }

    @objc private func clearArtistPressed() {
        onClearArtistFilter?()
    }
}
