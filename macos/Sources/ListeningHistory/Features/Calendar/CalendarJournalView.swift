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

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        bgLayer.backgroundColorProvider = { Theme.canvas.withAlphaComponent(0.92) }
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

    func update(month: CalendarJournalMonth, thresholdDays: Int) {
        titleLabel.stringValue = month.title
        if month.totalMilliseconds > 0 {
            metaLabel.stringValue = "\(FormatSupport.formatDuration(milliseconds: month.totalMilliseconds)) · \(month.activeDays)d"
            metaLabel.textColor = Theme.textSecondary
        } else if month.isInRange {
            metaLabel.stringValue = month.gapDayCount >= thresholdDays ? "Quiet stretch" : "No listening"
            metaLabel.textColor = Theme.textTertiary
        } else {
            metaLabel.stringValue = "Outside span"
            metaLabel.textColor = Theme.textTertiary
        }
    }

    func refreshAppearance() {
        bgLayer.setLayerBackground(Theme.canvas.withAlphaComponent(0.92))
        titleLabel.textColor = Theme.textPrimary
        metaLabel.textColor = Theme.textSecondary
    }
}

/// Primary Calendar (`.years`) destination:
/// - Editorial top bar with year switcher, Journal / Year (3×4 / 4×3) toggle, legend, and inspector button
/// - Virtualized `NSScrollView` driving a viewport-sized `CalendarJournalMetalView`
/// - Pinned sticky month header bar synced to scroll offset
/// - Docked trailing `CalendarDayInspectorView` drawer (ready for Phase 3 DuckDB wiring)
@MainActor
final class CalendarJournalView: NSView {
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
    private let documentSpacer = CalendarJournalDocumentSpacer()
    private let stickyHeader = CalendarStickyMonthHeader()
    private let topBar = LayerSurfaceView()
    private let topDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private let titleLabel = NSTextField(labelWithString: "Calendar")
    private let yearMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    private let modeControl = NSSegmentedControl(labels: ["Journal", "Year"], trackingMode: .selectOne, target: nil, action: nil)
    private let hoverLabel = NSTextField(labelWithString: "")
    private let filterChip = FilterChipButton()
    private let inspectorToggleButton = NSButton()
    private let legendStack = NSStackView()

    // Layout constraints for docked inspector drawer
    private var inspectorWidthConstraint: NSLayoutConstraint?
    private var scrollTrailingToContainer: NSLayoutConstraint?
    private var scrollTrailingToInspector: NSLayoutConstraint?
    private var stickyTopConstraint: NSLayoutConstraint?
    private var stickyLeadingConstraint: NSLayoutConstraint?
    private var stickyWidthConstraint: NSLayoutConstraint?
    private var stickyHeightConstraint: NSLayoutConstraint?
    private var lastViewportWidth: CGFloat = 0

    // State
    private(set) var mode: CalendarJournalMode = .journal
    private(set) var dataset: CalendarJournalDataset = .empty
    private(set) var availableYears: [Int] = []
    private(set) var activeYearFilter: Int?
    private(set) var selectedDayISO: String?
    private(set) var isInspectorOpen = false

    // Diagnostics / test hooks
    var stickyHeaderMonthTitle: String? {
        stickyHeader.isHidden ? nil : stickyHeader.displayedTitle
    }
    var isStickyHeaderVisible: Bool { !stickyHeader.isHidden }
    var activeMonthCount: Int { dataset.months.count }
    var currentScrollY: CGFloat { scrollView.contentView.bounds.origin.y }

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
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        wantsLayer = true
        setLayerBackground(Theme.canvas)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Calendar journal")

        buildTopBar()

        // Viewport container holds the virtualized Metal surface behind the transparent scroll view.
        let viewportContainer = NSView()
        viewportContainer.translatesAutoresizingMaskIntoConstraints = false
        viewportContainer.wantsLayer = true
        viewportContainer.clipsToBounds = true

        metalView.translatesAutoresizingMaskIntoConstraints = false
        metalView.onSelectDay = { [weak self] iso in
            guard let self else { return }
            self.selectedDayISO = iso
            self.setInspectorOpen(true)
            self.onSelectDay?(iso)
        }
        metalView.onClearDay = { [weak self] in
            guard let self else { return }
            self.selectedDayISO = nil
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

        // Scroll view receives native trackpad/wheel/scrollbar input and keeps a transparent document spacer.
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

        // Forward mouse hover & clicks seamlessly because scrollView sits on top for scrolling.
        // We actually place metalView BELOW scrollView ONLY for scrollbars, OR route pointer events
        // through a forwarding clip view — placing scrollView below metalView? No: NSScrollView must
        // receive wheel events, so we use a small passthrough subclass approach by putting
        // metalView inside scrollView's overlay and letting scrollWheel bubble up!
        scrollView.removeFromSuperview()
        viewportContainer.addSubview(scrollView)
        viewportContainer.addSubview(metalView)
        viewportContainer.addSubview(stickyHeader)

        // Ensure wheel events over metalView scroll the NSScrollView natively.
        metalViewForwardingSetup()

        inspectorView.translatesAutoresizingMaskIntoConstraints = false
        inspectorView.isHidden = true
        inspectorView.onClose = { [weak self] in
            guard let self else { return }
            self.setInspectorOpen(false)
            self.selectedDayISO = nil
            self.onClearDay?()
        }
        inspectorView.onStepDay = { [weak self] delta in
            self?.onStepDay?(delta)
        }
        inspectorView.onToggleArtist = { [weak self] idx in
            self?.onToggleArtist?(idx)
        }
        inspectorView.onOpenDetail = { [weak self] route in
            self?.onOpenDetail?(route)
        }

        topBar.translatesAutoresizingMaskIntoConstraints = false
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        addSubview(topBar)
        addSubview(topDivider)
        addSubview(viewportContainer)
        addSubview(inspectorView)

        let trailingToContainer = viewportContainer.trailingAnchor.constraint(equalTo: trailingAnchor)
        let trailingToInspector = viewportContainer.trailingAnchor.constraint(equalTo: inspectorView.leadingAnchor)
        let inspWidth = inspectorView.widthAnchor.constraint(equalToConstant: CalendarDayInspectorView.defaultWidth)
        self.scrollTrailingToContainer = trailingToContainer
        self.scrollTrailingToInspector = trailingToInspector
        self.inspectorWidthConstraint = inspWidth

        let stickyTop = stickyHeader.topAnchor.constraint(equalTo: viewportContainer.topAnchor)
        let stickyLead = stickyHeader.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor, constant: 24)
        let stickyW = stickyHeader.widthAnchor.constraint(equalToConstant: 400)
        let stickyH = stickyHeader.heightAnchor.constraint(equalToConstant: 40)
        self.stickyTopConstraint = stickyTop
        self.stickyLeadingConstraint = stickyLead
        self.stickyWidthConstraint = stickyW
        self.stickyHeightConstraint = stickyH

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 50),

            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDivider.topAnchor.constraint(equalTo: topBar.bottomAnchor),

            viewportContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailingToContainer,
            viewportContainer.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            viewportContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            scrollView.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: viewportContainer.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: viewportContainer.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: viewportContainer.bottomAnchor),

            metalView.leadingAnchor.constraint(equalTo: viewportContainer.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: viewportContainer.trailingAnchor, constant: -14),
            metalView.topAnchor.constraint(equalTo: viewportContainer.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: viewportContainer.bottomAnchor),

            stickyTop,
            stickyLead,
            stickyW,
            stickyH,

            inspectorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspectorView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            inspectorView.bottomAnchor.constraint(equalTo: bottomAnchor),
            inspWidth
        ])

        refreshAppearance()
    }

    private func metalViewForwardingSetup() {
        // Place the Metal viewport inside the window's scroll chain via local wheel forwarding.
        // We install a lightweight local event monitor only when attached? Even cleaner:
        // override scrollWheel in CalendarJournalView (or forward via responder chain).
        // Because metalView is a subview of viewportContainer and doesn't override scrollWheel,
        // AppKit bubbles scrollWheel up to CalendarJournalView, which forwards it to scrollView!
        // Let's keep that zero-overhead native responder chain behavior.
    }

    override func scrollWheel(with event: NSEvent) {
        scrollView.scrollWheel(with: event)
    }

    private func buildTopBar() {
        topBar.backgroundColorProvider = { Theme.canvas }

        titleLabel.font = FontSupport.system(size: 16, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary

        yearMenu.controlSize = .regular
        yearMenu.isBordered = false
        yearMenu.font = FontSupport.system(size: 13, weight: .semibold)
        yearMenu.contentTintColor = Theme.textPrimary
        yearMenu.addItem(withTitle: "All Years")
        yearMenu.setAccessibilityLabel("Calendar year")

        modeControl.selectedSegment = CalendarJournalMode.journal.rawValue
        modeControl.segmentStyle = .rounded
        modeControl.controlSize = .regular
        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))
        modeControl.setAccessibilityLabel("Calendar view mode")
        modeControl.setWidth(64, forSegment: 0)
        modeControl.setWidth(54, forSegment: 1)

        filterChip.target = self
        filterChip.action = #selector(clearArtistPressed)
        filterChip.isHidden = true

        hoverLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        hoverLabel.textColor = Theme.textSecondary
        hoverLabel.alignment = .right
        hoverLabel.lineBreakMode = .byTruncatingTail
        hoverLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Compact legend explaining intensity ramp, quiet-stretch hatch, and peak shimmer.
        legendStack.orientation = .horizontal
        legendStack.alignment = .centerY
        legendStack.spacing = 6
        let less = NSTextField(labelWithString: "Less")
        less.font = FontSupport.system(size: 10, weight: .regular)
        less.textColor = Theme.textTertiary
        legendStack.addArrangedSubview(less)
        let rampColors: [NSColor] = [
            NSColor(hex: 0x222225),
            NSColor(hex: 0x521E2F),
            NSColor(hex: 0xA82A46),
            NSColor(hex: 0xFF6B86),
            NSColor(hex: 0xFFB88F)
        ]
        for color in rampColors {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 2.5
            dot.layer?.backgroundColor = color.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 9),
                dot.heightAnchor.constraint(equalToConstant: 9)
            ])
            legendStack.addArrangedSubview(dot)
        }
        let more = NSTextField(labelWithString: "More")
        more.font = FontSupport.system(size: 10, weight: .regular)
        more.textColor = Theme.textTertiary
        legendStack.addArrangedSubview(more)

        inspectorToggleButton.isBordered = false
        inspectorToggleButton.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Toggle day inspector")
        inspectorToggleButton.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        inspectorToggleButton.contentTintColor = Theme.textSecondary
        inspectorToggleButton.toolTip = "Toggle Day Inspector"
        inspectorToggleButton.setAccessibilityLabel("Toggle day inspector")
        inspectorToggleButton.target = self
        inspectorToggleButton.action = #selector(toggleInspectorPressed)
        inspectorToggleButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            inspectorToggleButton.widthAnchor.constraint(equalToConstant: 28),
            inspectorToggleButton.heightAnchor.constraint(equalToConstant: 28)
        ])

        let leftStack = NSStackView(views: [titleLabel, yearMenu, modeControl, filterChip])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 10
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = NSStackView(views: [hoverLabel, legendStack, inspectorToggleButton])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 14
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        topBar.addSubview(leftStack)
        topBar.addSubview(rightStack)

        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 24),
            leftStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -16),

            rightStack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -18),
            rightStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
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
        self.availableYears = years.sorted()
        self.activeYearFilter = activeYear
        self.selectedDayISO = selectedDayISO
        rebuildYearMenu(activeYear: activeYear)

        if let artistName, !artistName.isEmpty {
            filterChip.setArtist(artistName)
            filterChip.isHidden = false
        } else {
            filterChip.isHidden = true
        }

        let displayYears = activeYear.map { [$0] } ?? availableYears
        // Compute a single global intensity scale across the full span so switching years keeps colors honest.
        let globalScale = CalendarIntensityScale.build(from: dailyTotals, in: validRange)
        let built = CalendarJournalDataset.build(
            years: displayYears,
            dailyTotals: dailyTotals,
            validRange: validRange,
            artistName: artistName,
            quietStretchThresholdDays: 14,
            scaleOverride: globalScale,
            descendingMonths: activeYear == nil ? descendingMonths : false
        )
        self.dataset = built
        syncLayoutAndMetal(force: true)
        if selectedDayISO != nil {
            setInspectorOpen(true)
        }
    }

    func setMode(_ newMode: CalendarJournalMode, scrollToMonth: (Int, Int)? = nil) {
        guard mode != newMode else {
            if let target = scrollToMonth {
                self.scrollToMonth(year: target.0, month: target.1)
            }
            return
        }
        mode = newMode
        modeControl.selectedSegment = newMode.rawValue
        syncLayoutAndMetal(force: true)
        if let target = scrollToMonth {
            self.scrollToMonth(year: target.0, month: target.1)
        } else {
            scrollTo(y: 0, ingestVelocity: false)
        }
    }

    func setInspectorOpen(_ open: Bool) {
        guard isInspectorOpen != open else { return }
        isInspectorOpen = open
        inspectorView.isHidden = !open
        scrollTrailingToContainer?.isActive = !open
        scrollTrailingToInspector?.isActive = open
        inspectorToggleButton.contentTintColor = open ? Theme.raspberryDeep : Theme.textSecondary
        needsLayout = true
        layoutSubtreeIfNeeded()
        syncLayoutAndMetal(force: true)
    }

    func updateSelectedDay(_ iso: String?, openInspector: Bool = true) {
        selectedDayISO = iso
        metalView.configure(dataset: dataset, mode: mode, selectedDayISO: iso, width: metalViewWidth())
        if iso != nil && openInspector {
            setInspectorOpen(true)
        } else if iso == nil {
            inspectorView.clear()
        }
        updateStickyHeader()
    }

    func scrollToMonth(year: Int, month: Int) {
        guard let idx = dataset.monthIndex(year: year, month: month),
              metalView.layoutModel.monthLayouts.indices.contains(idx) else { return }
        let frame = metalView.layoutModel.monthLayouts[idx].frame
        scrollTo(y: max(0, frame.minY - 8), ingestVelocity: false)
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
        updateStickyHeader()
    }

    override func layout() {
        super.layout()
        let w = metalViewWidth()
        if abs(w - lastViewportWidth) >= 0.5 {
            lastViewportWidth = w
            syncLayoutAndMetal(force: false)
        }
        legendStack.isHidden = bounds.width < 760
    }

    private func metalViewWidth() -> CGFloat {
        let w = metalView.bounds.width
        if w > 0 { return w }
        let fallback = bounds.width - (isInspectorOpen ? CalendarDayInspectorView.defaultWidth : 0) - 14
        return max(0, fallback)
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
        updateStickyHeader()
    }

    private func updateStickyHeader() {
        guard mode == .journal,
              let state = metalView.layoutModel.stickyHeader(forScrollY: scrollView.contentView.bounds.origin.y),
              dataset.months.indices.contains(state.monthIndex),
              metalView.layoutModel.monthLayouts.indices.contains(state.monthIndex) else {
            stickyHeader.isHidden = true
            return
        }
        let month = dataset.months[state.monthIndex]
        let mLayout = metalView.layoutModel.monthLayouts[state.monthIndex]
        stickyHeader.update(month: month, thresholdDays: dataset.quietStretchThresholdDays)
        stickyLeadingConstraint?.constant = mLayout.headerFrame.minX
        stickyWidthConstraint?.constant = mLayout.headerFrame.width
        stickyHeightConstraint?.constant = metalView.layoutModel.stickyHeaderHeight
        stickyTopConstraint?.constant = state.yOffset
        stickyHeader.isHidden = false
    }

    private func rebuildYearMenu(activeYear: Int?) {
        let menu = yearMenu.menu ?? NSMenu()
        while menu.numberOfItems > 1 {
            menu.removeItem(at: 1)
        }
        let allItem = NSMenuItem(title: "All Years", action: #selector(yearMenuSelected(_:)), keyEquivalent: "")
        allItem.target = self
        allItem.tag = -1
        allItem.state = activeYear == nil ? .on : .off
        menu.addItem(allItem)

        if !availableYears.isEmpty {
            menu.addItem(.separator())
            for y in availableYears.reversed() {
                let item = NSMenuItem(title: String(y), action: #selector(yearMenuSelected(_:)), keyEquivalent: "")
                item.target = self
                item.tag = y
                item.state = activeYear == y ? .on : .off
                menu.addItem(item)
            }
        }
        let title = activeYear.map(String.init) ?? "All Years"
        yearMenu.item(at: 0)?.title = title
        yearMenu.setAccessibilityValue(title)
    }

    func refreshAppearance() {
        setLayerBackground(Theme.canvas)
        topBar.setLayerBackground(Theme.canvas)
        titleLabel.textColor = Theme.textPrimary
        hoverLabel.textColor = Theme.textSecondary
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
        updateStickyHeader()
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        guard let next = CalendarJournalMode(rawValue: sender.selectedSegment) else { return }
        setMode(next)
    }

    @objc private func yearMenuSelected(_ sender: NSMenuItem) {
        if sender.tag < 0 {
            activeYearFilter = nil
            onSelectAllYears?()
        } else {
            activeYearFilter = sender.tag
            onSelectYear?(sender.tag)
        }
    }

    @objc private func clearArtistPressed() {
        onClearArtistFilter?()
    }

    @objc private func toggleInspectorPressed() {
        setInspectorOpen(!isInspectorOpen)
    }
}
