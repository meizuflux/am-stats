import AppKit

/// Interactive 12×31 calendar heatmap for exploring a calendar year by month or day.
/// Clicking a month label zooms into that month's daily bars; clicking a day tile
/// jumps into that month and selects the day so Day Detail opens immediately.
final class YearCalendarHeatmapView: NSView {
    var onSelectMonth: ((Int, Int) -> Void)?
    var onSelectDay: ((String, Int, Int) -> Void)?
    var onEscape: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "Click any month or day to explore")
    private let hoverLabel = NSTextField(labelWithString: "")
    let gridView = YearCalendarGridView()
    private let legendLabel = NSTextField(labelWithString: "Less")
    private let legendMoreLabel = NSTextField(labelWithString: "More")
    private var legendSwatches: [NSView] = []
    private var isCompactHeader = false
    private let compactHeaderWidth: CGFloat = 700

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        setAccessibilityRole(.group)
        setAccessibilityLabel("Year calendar heatmap")

        titleLabel.font = FontSupport.system(size: 13.5, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.init(490), for: .horizontal)

        subtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        subtitleLabel.textColor = Theme.textTertiary
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.init(480), for: .horizontal)

        hoverLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        hoverLabel.textColor = Theme.textSecondary
        hoverLabel.alignment = .right
        hoverLabel.maximumNumberOfLines = 1
        hoverLabel.lineBreakMode = .byTruncatingTail
        hoverLabel.setContentCompressionResistancePriority(.init(760), for: .horizontal)

        legendLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        legendLabel.textColor = Theme.textTertiary
        legendLabel.setContentCompressionResistancePriority(.init(760), for: .horizontal)
        legendMoreLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        legendMoreLabel.textColor = Theme.textTertiary
        legendMoreLabel.setContentCompressionResistancePriority(.init(760), for: .horizontal)

        let legendStack = NSStackView()
        legendStack.orientation = .horizontal
        legendStack.alignment = .centerY
        legendStack.spacing = 4
        legendStack.addArrangedSubview(legendLabel)
        for level in 0...4 {
            let swatch = NSView()
            swatch.wantsLayer = true
            swatch.layer?.cornerRadius = 2.5
            swatch.layer?.backgroundColor = YearCalendarGridView.color(forIntensity: CGFloat(level) / 4.0, inRange: true).cgColor
            swatch.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                swatch.widthAnchor.constraint(equalToConstant: 10),
                swatch.heightAnchor.constraint(equalToConstant: 10)
            ])
            legendSwatches.append(swatch)
            legendStack.addArrangedSubview(swatch)
        }
        legendStack.addArrangedSubview(legendMoreLabel)

        let leftHeader = NSStackView(views: [titleLabel, subtitleLabel])
        leftHeader.orientation = .horizontal
        leftHeader.alignment = .firstBaseline
        leftHeader.spacing = 10
        leftHeader.setContentCompressionResistancePriority(.init(490), for: .horizontal)

        let rightHeader = NSStackView(views: [hoverLabel, legendStack])
        rightHeader.orientation = .horizontal
        rightHeader.alignment = .centerY
        rightHeader.spacing = 14
        rightHeader.setContentCompressionResistancePriority(.init(760), for: .horizontal)

        let header = NSView()
        leftHeader.translatesAutoresizingMaskIntoConstraints = false
        rightHeader.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(leftHeader)
        header.addSubview(rightHeader)
        NSLayoutConstraint.activate([
            leftHeader.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            leftHeader.topAnchor.constraint(equalTo: header.topAnchor),
            leftHeader.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            rightHeader.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            rightHeader.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            rightHeader.leadingAnchor.constraint(greaterThanOrEqualTo: leftHeader.trailingAnchor, constant: 12)
        ])

        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.onHoverText = { [weak self] text in
            guard let self else { return }
            self.hoverLabel.stringValue = text ?? ""
            self.hoverLabel.toolTip = text
        }
        gridView.onSelectMonth = { [weak self] year, month in
            self?.onSelectMonth?(year, month)
        }
        gridView.onSelectDay = { [weak self] iso, year, month in
            self?.onSelectDay?(iso, year, month)
        }
        gridView.onEscape = { [weak self] in
            self?.onEscape?()
        }

        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(gridView)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 14),

            gridView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            gridView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            gridView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            gridView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            gridView.heightAnchor.constraint(equalToConstant: 244)
        ])

        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(
        year: Int,
        dailyTotals: [Int: Int64],
        validRange: ClosedRange<Int>,
        selectedMonth: Int?,
        selectedDayISO: String?,
        artistName: String?
    ) {
        let artist = artistName.flatMap { $0.isEmpty ? nil : $0 }
        let title = artist.map { "\(year) calendar · \($0)" } ?? "\(year) calendar"
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        let artistContext = artist.map { " for \($0)" } ?? ""
        updateHeaderLayout()
        needsLayout = true
        gridView.update(
            year: year,
            dailyTotals: dailyTotals,
            validRange: validRange,
            selectedMonth: selectedMonth,
            selectedDayISO: selectedDayISO
        )
        let activeDays = dailyTotals.filter { validRange.contains($0.key) && $0.value > 0 }.count
        setAccessibilityLabel("\(year) listening calendar\(artistContext), \(activeDays) active \(activeDays == 1 ? "day" : "days"). Use arrow keys and Return to explore months or days, Escape to step back.")
    }

    override func layout() {
        updateHeaderLayout()
        super.layout()
    }

    private func updateHeaderLayout() {
        guard bounds.width > 0 else { return }
        let compact = bounds.width < compactHeaderWidth
        guard compact != isCompactHeader else { return }
        isCompactHeader = compact
        subtitleLabel.isHidden = compact
    }

    func refreshAppearance() {
        layer?.backgroundColor = Theme.surface.cgColor
        layer?.borderColor = Theme.borderSubtle.cgColor
        titleLabel.textColor = Theme.textPrimary
        subtitleLabel.textColor = Theme.textTertiary
        hoverLabel.textColor = Theme.textSecondary
        legendLabel.textColor = Theme.textTertiary
        legendMoreLabel.textColor = Theme.textTertiary
        for (idx, swatch) in legendSwatches.enumerated() {
            swatch.layer?.backgroundColor = YearCalendarGridView.color(forIntensity: CGFloat(idx) / 4.0, inRange: true).cgColor
        }
        gridView.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }
}

final class YearCalendarAccessibilityElement: NSAccessibilityElement {
    enum Kind: Equatable { case month(Int), day(Int) }

    weak var owner: YearCalendarGridView?
    let kind: Kind

    init(owner: YearCalendarGridView, kind: Kind) {
        self.owner = owner
        self.kind = kind
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityElement(true)
        setAccessibilityParent(owner)
    }

    override func accessibilityFrame() -> NSRect {
        guard Thread.isMainThread, let owner else { return .zero }
        return MainActor.assumeIsolated { [kind] in
            guard let window = owner.window else { return .zero }
            let rect: NSRect
            switch kind {
            case .month(let month): rect = owner.monthRect(month: month)
            case .day(let dayNumber): rect = owner.dayRect(forDayNumber: dayNumber) ?? .zero
            }
            return window.convertToScreen(owner.convert(rect, to: nil))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard Thread.isMainThread, let owner else { return false }
        return MainActor.assumeIsolated { [kind] in owner.activateAccessibilityElement(kind) }
    }
}

final class YearCalendarGridView: NSView {
    var onHoverText: ((String?) -> Void)?
    var onSelectMonth: ((Int, Int) -> Void)?
    var onSelectDay: ((String, Int, Int) -> Void)?
    var onEscape: (() -> Void)?
    private(set) var lastFocusAnnouncement: String?

    private struct DayCell {
        let month: Int
        let day: Int
        let dayNumber: Int
        let iso: String
        let tooltip: String
        let milliseconds: Int64
        let inRange: Bool
        let rect: NSRect
    }

    private var year = 2025
    private var dailyTotals: [Int: Int64] = [:]
    private var validRange: ClosedRange<Int> = 0...0
    private(set) var maxMilliseconds: Int64 = 1
    private var selectedMonth: Int?
    private var selectedDayISO: String?
    private(set) var focusedDayNumber: Int?
    private var hoveredKey: String?
    private var hoveredMonth: Int?
    private var trackingArea: NSTrackingArea?
    private var monthAccessibilityElements: [YearCalendarAccessibilityElement] = []
    private var dayAccessibilityElements: [YearCalendarAccessibilityElement] = []

    private let monthLabelWidth: CGFloat = 44
    private let dayHeaderHeight: CGFloat = 18
    private let cellGap: CGFloat = 3

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Year calendar")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    static func color(forIntensity raw: CGFloat, inRange: Bool) -> NSColor {
        guard inRange else { return .clear }
        let t = max(0, min(1, raw))
        if t <= 0 { return NSColor(white: 1.0, alpha: 0.09) }
        let base = Theme.raspberrySoft.usingColorSpace(.sRGB) ?? Theme.raspberrySoft
        // Smooth perceptually distinct steps so light days remain clearly visible.
        let alpha = 0.24 + 0.72 * pow(t, 0.72)
        return base.withAlphaComponent(alpha)
    }

    func update(
        year: Int,
        dailyTotals: [Int: Int64],
        validRange: ClosedRange<Int>,
        selectedMonth: Int?,
        selectedDayISO: String?
    ) {
        let yearChanged = year != self.year
        let rangeChanged = validRange != self.validRange
        self.year = year
        self.dailyTotals = dailyTotals
        self.validRange = validRange
        if yearChanged {
            focusedDayNumber = nil
        } else if rangeChanged, let focused = focusedDayNumber {
            let yearStart = CivilDate(year: year, month: 1, day: 1).dayNumber
            let yearEnd = CivilDate(year: year, month: 12, day: 31).dayNumber
            let lower = max(validRange.lowerBound, yearStart)
            let upper = min(validRange.upperBound, yearEnd)
            focusedDayNumber = lower <= upper ? min(upper, max(lower, focused)) : nil
        }
        self.maxMilliseconds = max(1, dailyTotals.filter { validRange.contains($0.key) }.values.max() ?? 1)
        self.selectedMonth = selectedMonth
        self.selectedDayISO = selectedDayISO
        self.hoveredKey = nil
        self.hoveredMonth = nil
        onHoverText?(nil)
        refreshAccessibility(rebuild: yearChanged)
        needsDisplay = true
    }

    func daysInMonth(year: Int, month: Int) -> Int {
        let nextYear = month == 12 ? year + 1 : year
        let nextMonth = month == 12 ? 1 : month + 1
        return CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber
            - CivilDate(year: year, month: month, day: 1).dayNumber
    }

    func isMonthInRange(_ month: Int) -> Bool {
        guard (1...12).contains(month), validRange.lowerBound <= validRange.upperBound else { return false }
        let start = CivilDate(year: year, month: month, day: 1).dayNumber
        let end = start + daysInMonth(year: year, month: month) - 1
        return start <= validRange.upperBound && end >= validRange.lowerBound
    }

    private func geometry() -> (cellW: CGFloat, cellH: CGFloat, originX: CGFloat, originY: CGFloat) {
        let usableW = max(100, bounds.width - monthLabelWidth - 4)
        let usableH = max(100, bounds.height - dayHeaderHeight - 2)
        let cellW = max(6, (usableW - cellGap * 30) / 31)
        let cellH = max(8, (usableH - cellGap * 11) / 12)
        return (cellW, cellH, monthLabelWidth, dayHeaderHeight)
    }

    func monthRect(month: Int) -> NSRect {
        let g = geometry()
        let y = g.originY + CGFloat(month - 1) * (g.cellH + cellGap)
        return NSRect(x: 0, y: y, width: monthLabelWidth - 6, height: g.cellH)
    }

    func dayRect(forDayNumber dayNumber: Int) -> NSRect? {
        cells().first { $0.dayNumber == dayNumber }?.rect
    }

    private func cells() -> [DayCell] {
        let g = geometry()
        var result: [DayCell] = []
        result.reserveCapacity(366)
        for month in 1...12 {
            let count = daysInMonth(year: year, month: month)
            let y = g.originY + CGFloat(month - 1) * (g.cellH + cellGap)
            for day in 1...count {
                let date = CivilDate(year: year, month: month, day: day)
                let num = date.dayNumber
                let x = g.originX + CGFloat(day - 1) * (g.cellW + cellGap)
                result.append(DayCell(
                    month: month,
                    day: day,
                    dayNumber: num,
                    iso: date.isoString,
                    tooltip: date.tooltipLabel,
                    milliseconds: dailyTotals[num] ?? 0,
                    inRange: validRange.contains(num),
                    rect: NSRect(x: x, y: y, width: g.cellW, height: g.cellH)
                ))
            }
        }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let g = geometry()

        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.monospacedDigit(size: 9.5, weight: .medium),
            .foregroundColor: Theme.textTertiary
        ]
        for day in [1, 5, 10, 15, 20, 25, 30] {
            let s = "\(day)" as NSString
            let size = s.size(withAttributes: headerAttrs)
            let x = g.originX + CGFloat(day - 1) * (g.cellW + cellGap) + (g.cellW - size.width) / 2
            s.draw(at: NSPoint(x: x, y: 2), withAttributes: headerAttrs)
        }

        for month in 1...12 {
            let rect = monthRect(month: month)
            let isSelected = selectedMonth == month
            let isHovered = hoveredMonth == month
            if isSelected || isHovered {
                let bg = NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: 1), xRadius: 4, yRadius: 4)
                (isSelected ? Theme.raspberrySoft.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.08)).setFill()
                bg.fill()
            }
            let name = CivilDate.monthNames[month - 1] as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.system(size: 11, weight: isSelected ? .semibold : .medium),
                .foregroundColor: isSelected ? Theme.raspberryDeep : (isHovered ? Theme.textPrimary : Theme.textSecondary)
            ]
            let size = name.size(withAttributes: attrs)
            name.draw(at: NSPoint(x: rect.minX + 6, y: rect.midY - size.height / 2), withAttributes: attrs)
        }

        for cell in cells() {
            let isSelectedDay = cell.iso == selectedDayISO
            let isFocusedDay = cell.dayNumber == focusedDayNumber
            let isHoveredDay = cell.iso == hoveredKey
            let intensity = cell.milliseconds > 0 ? CGFloat(cell.milliseconds) / CGFloat(maxMilliseconds) : 0
            let path = NSBezierPath(roundedRect: cell.rect, xRadius: 3.5, yRadius: 3.5)
            if cell.inRange {
                Self.color(forIntensity: intensity, inRange: true).setFill()
                path.fill()
            } else {
                NSColor.white.withAlphaComponent(0.11).setStroke()
                let dashed = NSBezierPath(roundedRect: cell.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
                dashed.lineWidth = 0.75
                let pattern: [CGFloat] = [2, 2]
                dashed.setLineDash(pattern, count: pattern.count, phase: 0)
                dashed.stroke()
            }

            if isSelectedDay || isFocusedDay {
                Theme.textPrimary.setStroke()
                path.lineWidth = isFocusedDay ? 2.0 : 1.75
                path.stroke()
            } else if isHoveredDay {
                Theme.textPrimary.withAlphaComponent(0.85).setStroke()
                path.lineWidth = 1.25
                path.stroke()
            } else if selectedMonth == cell.month && cell.inRange {
                Theme.raspberrySoft.withAlphaComponent(0.32).setStroke()
                path.lineWidth = 0.75
                path.stroke()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let newMonth = (1...12).first { isMonthInRange($0) && monthRect(month: $0).contains(point) }
        let hitCell = cells().first { $0.rect.contains(point) }
        let newKey = hitCell?.iso
        if newMonth != hoveredMonth || newKey != hoveredKey {
            hoveredMonth = newMonth
            hoveredKey = newKey
            if let hitCell {
                let dur = hitCell.milliseconds > 0
                    ? FormatSupport.formatDuration(milliseconds: hitCell.milliseconds)
                    : (hitCell.inRange ? "No listening" : "Outside export")
                onHoverText?("\(hitCell.tooltip) · \(dur)")
            } else if let newMonth {
                onHoverText?("Explore \(CivilDate.monthNames[newMonth - 1]) \(year)")
            } else {
                onHoverText?(nil)
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredKey != nil || hoveredMonth != nil {
            hoveredKey = nil
            hoveredMonth = nil
            onHoverText?(nil)
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        if let month = (1...12).first(where: { isMonthInRange($0) && monthRect(month: $0).contains(point) }) {
            onSelectMonth?(year, month)
            return
        }
        if let cell = cells().first(where: { $0.rect.contains(point) && $0.inRange }) {
            focusedDayNumber = cell.dayNumber
            refreshAccessibility()
            onSelectDay?(cell.iso, year, cell.month)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Escape
            onEscape?()
        case 123: // Left
            moveFocus(dayDelta: -1)
        case 124: // Right
            moveFocus(dayDelta: 1)
        case 126: // Up (previous month)
            moveFocus(monthDelta: -1)
        case 125: // Down (next month)
            moveFocus(monthDelta: 1)
        case 36, 76, 49: // Return / Enter / Space
            guard let num = focusedDayNumber, validRange.contains(num) else { return }
            activateAccessibilityElement(.day(num))
        default:
            super.keyDown(with: event)
        }
    }

    private func durationText(for cell: DayCell) -> String {
        cell.milliseconds > 0 ? FormatSupport.formatDuration(milliseconds: cell.milliseconds) : "No listening"
    }

    private func refreshAccessibility(rebuild: Bool = false) {
        if rebuild || monthAccessibilityElements.isEmpty || dayAccessibilityElements.isEmpty {
            monthAccessibilityElements = (1...12).map { YearCalendarAccessibilityElement(owner: self, kind: .month($0)) }
            dayAccessibilityElements = cells().map { YearCalendarAccessibilityElement(owner: self, kind: .day($0.dayNumber)) }
        }
        let cellsByDay = Dictionary(uniqueKeysWithValues: cells().map { ($0.dayNumber, $0) })
        for element in dayAccessibilityElements {
            guard case .day(let dayNumber) = element.kind, let cell = cellsByDay[dayNumber] else { continue }
            element.setAccessibilityIdentifier(cell.iso)
            element.setAccessibilityLabel(cell.tooltip)
            element.setAccessibilityValue("\(cell.tooltip) · \(durationText(for: cell))")
            element.setAccessibilityEnabled(cell.inRange)
            element.setAccessibilitySelected(cell.iso == selectedDayISO)
            element.setAccessibilityFocused(cell.dayNumber == focusedDayNumber)
        }
        for element in monthAccessibilityElements {
            guard case .month(let month) = element.kind else { continue }
            let inRange = isMonthInRange(month)
            let name = "\(CivilDate.monthNames[month - 1]) \(year)"
            element.setAccessibilityIdentifier(String(format: "%04d-%02d", year, month))
            element.setAccessibilityLabel(name)
            element.setAccessibilityValue(inRange ? "Explore \(name)" : "\(name) · Outside export")
            element.setAccessibilityEnabled(inRange)
            element.setAccessibilitySelected(selectedMonth == month)
        }
        setAccessibilityLabel("\(year) calendar")
        let focusValue = focusedDayNumber.flatMap { cellsByDay[$0] }.map { "\($0.tooltip) · \(durationText(for: $0))" }
        setAccessibilityValue(focusValue ?? selectedMonth.map { "\(CivilDate.monthNames[$0 - 1]) \(year) selected" })
    }

    @discardableResult
    func activateAccessibilityElement(_ kind: YearCalendarAccessibilityElement.Kind) -> Bool {
        switch kind {
        case .month(let month):
            guard isMonthInRange(month) else { return false }
            window?.makeFirstResponder(self)
            selectedMonth = month
            onSelectMonth?(year, month)
            refreshAccessibility()
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            return true
        case .day(let dayNumber):
            guard let cell = cells().first(where: { $0.dayNumber == dayNumber }), cell.inRange else { return false }
            window?.makeFirstResponder(self)
            focusedDayNumber = cell.dayNumber
            selectedMonth = cell.month
            selectedDayISO = cell.iso
            onSelectDay?(cell.iso, year, cell.month)
            refreshAccessibility()
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            announceFocus("\(cell.tooltip) · \(durationText(for: cell))")
            return true
        }
    }

    private func announceFocus(_ text: String) {
        lastFocusAnnouncement = text
        guard let focusedDayNumber,
              let element = dayAccessibilityElements.first(where: { $0.kind == .day(focusedDayNumber) }) else { return }
        NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
        if let app = NSApp { NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
    }

    override func accessibilityChildren() -> [Any]? { monthAccessibilityElements + dayAccessibilityElements.filter { $0.isAccessibilityEnabled() } }

    override func accessibilitySelectedChildren() -> [Any]? { monthAccessibilityElements.filter { $0.isAccessibilitySelected() } + dayAccessibilityElements.filter { $0.isAccessibilitySelected() } }

    override var accessibilityFocusedUIElement: Any? {
        // AppKit calls this override nonisolated; only read live focus state on the UI thread.
        guard Thread.isMainThread else { return nil }
        let key = "YearCalendarGridView.focusedElement"
        defer { Thread.current.threadDictionary.removeObject(forKey: key) }
        MainActor.assumeIsolated {
            let focusedElement: AnyObject
            if let focusedDayNumber,
               let element = dayAccessibilityElements.first(where: { $0.kind == .day(focusedDayNumber) }) {
                focusedElement = element
            } else {
                focusedElement = self
            }
            Thread.current.threadDictionary[key] = focusedElement
        }
        return Thread.current.threadDictionary[key]
    }

    override func accessibilityPerformPress() -> Bool {
        focusedDayNumber.map { activateAccessibilityElement(.day($0)) } ?? false
    }

    func moveFocus(dayDelta: Int = 0, monthDelta: Int = 0) {
        guard validRange.lowerBound <= validRange.upperBound else { return }
        let current = focusedDayNumber ?? validRange.lowerBound
        var target = current
        if dayDelta != 0 {
            target = min(validRange.upperBound, max(validRange.lowerBound, current + dayDelta))
        } else if monthDelta != 0 {
            let date = CivilDate.fromDayNumber(current)
            let nextMonth = max(1, min(12, date.month + monthDelta))
            let maxDay = daysInMonth(year: year, month: nextMonth)
            let clamped = CivilDate(year: year, month: nextMonth, day: min(date.day, maxDay)).dayNumber
            target = min(validRange.upperBound, max(validRange.lowerBound, clamped))
        }
        focusedDayNumber = target
        let date = CivilDate.fromDayNumber(target)
        let ms = dailyTotals[target] ?? 0
        let dur = ms > 0 ? FormatSupport.formatDuration(milliseconds: ms) : "No listening"
        let text = "\(date.tooltipLabel) · \(dur)"
        onHoverText?(text)
        refreshAccessibility()
        announceFocus(text)
        needsDisplay = true
    }
}
