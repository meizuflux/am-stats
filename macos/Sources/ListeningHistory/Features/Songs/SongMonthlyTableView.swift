import AppKit

final class SongMonthlyTableView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let monthsTitleLabel = NSTextField(labelWithString: "MONTH BY MONTH")
    let monthsEmptyLabel = NSTextField(wrappingLabelWithString: "No monthly plays recorded for this song.")
    let monthsTable = NSTableView()
    let monthsScroll = NSScrollView()
    let sparkChartView = SongMonthlySparkChartView()
    let viewToggleButton = HomeLinkButton(title: "List", target: nil, action: nil)

    private let tableHeaderRow = NSView()
    private let tableHeaderLine = NSView()

    private(set) var displayedMonths: [SongMonth] = []
    private var maxMonthPlays: Int = 0
    private var peakMonthKey: String?
    private var playsUnavailable: Bool = false
    private var lastTableFitWidth: CGFloat = -1
    private let supportsChartMode: Bool
    private var isShowingChart: Bool
    private var chartHeightConstraint: NSLayoutConstraint?
    private var chartBottomConstraint: NSLayoutConstraint?
    private var scrollBottomConstraint: NSLayoutConstraint?
    var onModeChange: ((Bool) -> Void)?

    /// - Parameters:
    ///   - contentInset: Leading/trailing inset for section title and empty state.
    ///   - tableInset: Leading/trailing inset for the table header row and scroll view
    ///     (e.g. `14` inside a padded card, `-4` in an edge-aligned editorial column to
    ///     line row text up with the `0` leading edge).
    ///   - prefersChart: When `true`, shows a compact chronological bar chart with an
    ///     inline `List` / `Chart` toggle instead of expanding a tall table by default.
    init(contentInset: CGFloat = 18, tableInset: CGFloat = 14, prefersChart: Bool = false) {
        self.supportsChartMode = prefersChart
        self.isShowingChart = prefersChart
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        monthsTitleLabel.attributedStringValue = NSAttributedString(string: prefersChart ? "PLAYS BY MONTH" : "MONTH BY MONTH", attributes: [
            .font: Typography.system(9.5, .semibold),
            .foregroundColor: Theme.mutedInk,
            .kern: 0.75
        ])
        monthsTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        viewToggleButton.isBordered = false
        viewToggleButton.font = FontSupport.system(size: 11.5, weight: .medium)
        viewToggleButton.contentTintColor = Theme.raspberryDeep
        viewToggleButton.focusRingType = .exterior
        viewToggleButton.target = self
        viewToggleButton.action = #selector(toggleDisplayMode)
        viewToggleButton.isHidden = !prefersChart
        viewToggleButton.translatesAutoresizingMaskIntoConstraints = false

        sparkChartView.isHidden = true
        sparkChartView.translatesAutoresizingMaskIntoConstraints = false

        buildTableHeader()

        monthsEmptyLabel.font = Typography.system(12.5, .regular)
        monthsEmptyLabel.textColor = Theme.secondaryInk
        monthsEmptyLabel.maximumNumberOfLines = 0
        monthsEmptyLabel.isHidden = true
        monthsEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        configureMonthsTable()
        monthsScroll.drawsBackground = false
        monthsScroll.borderType = .noBorder
        monthsScroll.hasVerticalScroller = true
        monthsScroll.hasHorizontalScroller = false
        monthsScroll.autohidesScrollers = true
        monthsScroll.documentView = monthsTable
        monthsScroll.translatesAutoresizingMaskIntoConstraints = false

        for view in [monthsTitleLabel, viewToggleButton, sparkChartView, tableHeaderRow, monthsScroll, monthsEmptyLabel] as [NSView] {
            addSubview(view)
        }

        let chartHeight = sparkChartView.heightAnchor.constraint(equalToConstant: 96)
        chartHeightConstraint = chartHeight
        let chartBottom = sparkChartView.bottomAnchor.constraint(equalTo: bottomAnchor)
        chartBottomConstraint = chartBottom
        let scrollBottom = monthsScroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        scrollBottomConstraint = scrollBottom
        chartBottom.isActive = prefersChart
        scrollBottom.isActive = !prefersChart

        NSLayoutConstraint.activate([
            monthsTitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: contentInset),
            monthsTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: viewToggleButton.leadingAnchor, constant: -8),
            monthsTitleLabel.topAnchor.constraint(equalTo: topAnchor),

            viewToggleButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -contentInset),
            viewToggleButton.centerYAnchor.constraint(equalTo: monthsTitleLabel.centerYAnchor),

            sparkChartView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: contentInset),
            sparkChartView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -contentInset),
            sparkChartView.topAnchor.constraint(equalTo: monthsTitleLabel.bottomAnchor, constant: 8),
            chartHeight,

            tableHeaderRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: tableInset),
            tableHeaderRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -tableInset),
            tableHeaderRow.topAnchor.constraint(equalTo: monthsTitleLabel.bottomAnchor, constant: 6),
            tableHeaderRow.heightAnchor.constraint(equalToConstant: 20),

            monthsScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: tableInset),
            monthsScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -tableInset),
            monthsScroll.topAnchor.constraint(equalTo: tableHeaderRow.bottomAnchor, constant: 2),

            monthsEmptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: contentInset),
            monthsEmptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -contentInset),
            monthsEmptyLabel.topAnchor.constraint(equalTo: monthsTitleLabel.bottomAnchor, constant: 10),
            monthsEmptyLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])

        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    @discardableResult
    func update(song: SongRecord?, peakEntry: SongMonth? = nil) -> Bool {
        guard let song else {
            displayedMonths = []
            maxMonthPlays = 0
            peakMonthKey = nil
            playsUnavailable = false
            monthsTitleLabel.isHidden = true
            tableHeaderRow.isHidden = true
            monthsScroll.isHidden = true
            monthsEmptyLabel.isHidden = true
            monthsTable.reloadData()
            return false
        }

        let resolvedPeak = peakEntry ?? song.months.max { lhs, rhs in
            if lhs.plays != rhs.plays { return lhs.plays < rhs.plays }
            if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds < rhs.milliseconds }
            return lhs.month < rhs.month
        }

        displayedMonths = song.monthsNewestFirst
        playsUnavailable = song.hasUnknownPlayCounts
        maxMonthPlays = resolvedPeak?.plays ?? 0
        peakMonthKey = !playsUnavailable && (resolvedPeak?.plays ?? 0) > 0 ? resolvedPeak?.month : nil

        let showMultiMonth = displayedMonths.count >= 2
        if supportsChartMode {
            isShowingChart = true
        }
        monthsTitleLabel.isHidden = !showMultiMonth
        viewToggleButton.isHidden = !(supportsChartMode && showMultiMonth)
        monthsEmptyLabel.isHidden = !displayedMonths.isEmpty
        sparkChartView.update(months: Array(displayedMonths.reversed()), peakMonthKey: peakMonthKey, playsUnavailable: playsUnavailable)
        applyDisplayMode(visible: showMultiMonth)

        monthsTable.reloadData()
        monthsTable.sizeLastColumnToFit()
        return showMultiMonth
    }

    var showsChart: Bool { supportsChartMode && isShowingChart }

    @objc private func toggleDisplayMode() {
        guard supportsChartMode else { return }
        isShowingChart.toggle()
        applyDisplayMode(visible: displayedMonths.count >= 2)
        onModeChange?(isShowingChart)
    }

    private func applyDisplayMode(visible: Bool) {
        let showChart = visible && supportsChartMode && isShowingChart
        let showTable = visible && !(supportsChartMode && isShowingChart)
        sparkChartView.isHidden = !showChart
        chartHeightConstraint?.constant = showChart ? 96 : 0
        tableHeaderRow.isHidden = !showTable
        monthsScroll.isHidden = !showTable
        if showChart {
            scrollBottomConstraint?.isActive = false
            chartBottomConstraint?.isActive = true
        } else {
            chartBottomConstraint?.isActive = false
            scrollBottomConstraint?.isActive = true
        }
        if supportsChartMode {
            let label = isShowingChart ? "PLAYS BY MONTH" : "MONTH BY MONTH"
            monthsTitleLabel.attributedStringValue = NSAttributedString(string: label, attributes: [
                .font: Typography.system(9.5, .semibold),
                .foregroundColor: Theme.mutedInk,
                .kern: 0.75
            ])
            viewToggleButton.title = isShowingChart ? "List" : "Chart"
            viewToggleButton.setAccessibilityLabel(isShowingChart ? "Show month-by-month list" : "Show plays-by-month chart")
        }
    }

    func refreshAppearance() {
        tableHeaderLine.layer?.backgroundColor = resolvedCGColor(Theme.divider.withAlphaComponent(0.75))
    }

    private func buildTableHeader() {
        tableHeaderRow.translatesAutoresizingMaskIntoConstraints = false

        func headerLabel(_ text: String, alignment: NSTextAlignment) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            label.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
                .font: Typography.system(9.5, .semibold),
                .foregroundColor: Theme.mutedInk,
                .kern: 0.55,
                .paragraphStyle: style
            ])
            label.alignment = alignment
            label.translatesAutoresizingMaskIntoConstraints = false
            return label
        }

        let month = headerLabel("Month", alignment: .left)
        let plays = headerLabel("Plays", alignment: .right)
        let skips = headerLabel("Skips", alignment: .right)
        let time = headerLabel("Time", alignment: .right)
        let line = tableHeaderLine
        line.wantsLayer = true
        line.translatesAutoresizingMaskIntoConstraints = false

        for view in [month, plays, skips, time, line] as [NSView] {
            tableHeaderRow.addSubview(view)
        }
        NSLayoutConstraint.activate([
            month.leadingAnchor.constraint(equalTo: tableHeaderRow.leadingAnchor, constant: 17),
            month.widthAnchor.constraint(equalToConstant: 78),
            month.centerYAnchor.constraint(equalTo: tableHeaderRow.centerYAnchor),

            plays.widthAnchor.constraint(equalToConstant: 46),
            plays.trailingAnchor.constraint(equalTo: skips.leadingAnchor, constant: -8),
            plays.centerYAnchor.constraint(equalTo: tableHeaderRow.centerYAnchor),

            skips.widthAnchor.constraint(equalToConstant: 44),
            skips.trailingAnchor.constraint(equalTo: time.leadingAnchor, constant: -8),
            skips.centerYAnchor.constraint(equalTo: tableHeaderRow.centerYAnchor),

            time.widthAnchor.constraint(equalToConstant: 62),
            time.trailingAnchor.constraint(equalTo: tableHeaderRow.trailingAnchor, constant: -8),
            time.centerYAnchor.constraint(equalTo: tableHeaderRow.centerYAnchor),

            line.leadingAnchor.constraint(equalTo: tableHeaderRow.leadingAnchor, constant: 6),
            line.trailingAnchor.constraint(equalTo: tableHeaderRow.trailingAnchor, constant: -6),
            line.bottomAnchor.constraint(equalTo: tableHeaderRow.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    private func configureMonthsTable() {
        monthsTable.backgroundColor = .clear
        monthsTable.rowHeight = 30
        monthsTable.intercellSpacing = NSSize(width: 0, height: 1)
        monthsTable.selectionHighlightStyle = .none
        monthsTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        monthsTable.allowsColumnSelection = false
        monthsTable.headerView = nil
        monthsTable.dataSource = self
        monthsTable.delegate = self
        monthsTable.setAccessibilityLabel("Monthly song history")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("month-row"))
        column.title = "Month history"
        column.width = 360
        column.minWidth = 240
        column.resizingMask = .autoresizingMask
        monthsTable.addTableColumn(column)
    }

    override func layout() {
        super.layout()
        let width = monthsScroll.bounds.width
        if abs(width - lastTableFitWidth) > 0.5 {
            lastTableFitWidth = width
            monthsTable.sizeLastColumnToFit()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedMonths.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayedMonths.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("SongMonthRowView")
        let rowView: SongMonthRowView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? SongMonthRowView {
            rowView = reused
        } else {
            rowView = SongMonthRowView()
            rowView.identifier = identifier
        }
        let entry = displayedMonths[row]
        rowView.configure(
            entry: entry,
            maxPlays: maxMonthPlays,
            isPeak: entry.month == peakMonthKey && displayedMonths.count > 1,
            isLast: row == displayedMonths.count - 1,
            playsUnavailable: playsUnavailable
        )
        return rowView
    }
}

/// One calendar month on the chart's time axis. `entry` is nil for months with
/// no recorded row: the chart keeps the slot so time stays to scale, but never
/// claims "0 plays" for it (no row means nothing was recorded, not a measured zero).
struct SongMonthSlot: Equatable {
    let month: String
    let entry: SongMonth?
}

enum SongMonthlyChartModel {
    /// Every calendar month from the first to the last recorded month, in order.
    static func slots(for months: [SongMonth]) -> [SongMonthSlot] {
        let byKey = Dictionary(months.map { ($0.month, $0) }, uniquingKeysWith: { first, _ in first })
        let keys = byKey.keys.sorted()
        guard let first = keys.first, let last = keys.last,
              let start = parse(first), let end = parse(last), start <= end else {
            return months.map { SongMonthSlot(month: $0.month, entry: $0) }
        }
        var slots: [SongMonthSlot] = []
        var cursor = start
        while cursor <= end {
            let key = String(format: "%04d-%02d", cursor / 12, cursor % 12 + 1)
            slots.append(SongMonthSlot(month: key, entry: byKey[key]))
            cursor += 1
        }
        return slots
    }

    /// Month index (year * 12 + zero-based month) or nil for malformed keys.
    private static func parse(_ key: String) -> Int? {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) else { return nil }
        return year * 12 + month - 1
    }

    static func readout(for slot: SongMonthSlot, playsUnavailable: Bool) -> String {
        let title = SongsPresentation.monthTitle(slot.month)
        guard let m = slot.entry else {
            return playsUnavailable ? "\(title) · no recorded listening" : "\(title) · no recorded plays"
        }
        if playsUnavailable {
            return "\(title) · Plays unavailable · \(FormatSupport.formatDuration(milliseconds: m.milliseconds))"
        }
        let playsWord = m.plays == 1 ? "play" : "plays"
        return "\(title) · \(m.plays) \(playsWord) · \(m.skips) skip\(m.skips == 1 ? "" : "s") · \(FormatSupport.formatDuration(milliseconds: m.milliseconds))"
    }
}

final class SongMonthlySparkChartView: NSView {
    private(set) var slots: [SongMonthSlot] = []
    private var peakMonthKey: String?
    private var playsUnavailable: Bool = false
    private var hoveredIndex: Int?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    func update(months: [SongMonth], peakMonthKey: String?, playsUnavailable: Bool = false) {
        self.slots = SongMonthlyChartModel.slots(for: months)
        self.peakMonthKey = peakMonthKey
        self.playsUnavailable = playsUnavailable
        hoveredIndex = nil
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let inside = HoverTracker.refresh(
            on: self,
            replacing: &trackingArea,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        )
        if !inside && hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let idx = barIndex(at: pt)
        if idx != hoveredIndex {
            hoveredIndex = idx
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
    }

    private func barArea() -> NSRect {
        let top: CGFloat = 18
        let bottom: CGFloat = 18
        return NSRect(x: 0, y: top, width: max(20, bounds.width), height: max(20, bounds.height - top - bottom))
    }

    func barIndex(at pt: NSPoint) -> Int? {
        guard !slots.isEmpty else { return nil }
        let area = barArea()
        guard pt.x >= area.minX && pt.x <= area.maxX && pt.y >= area.minY - 6 && pt.y <= area.maxY + 6 else {
            return nil
        }
        let step = area.width / CGFloat(slots.count)
        let idx = Int((pt.x - area.minX) / max(1, step))
        return slots.indices.contains(idx) ? idx : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !slots.isEmpty, bounds.width > 40, bounds.height > 40 else { return }
        let area = barArea()

        let readoutText: String
        let readoutColor: NSColor
        if let idx = hoveredIndex, slots.indices.contains(idx) {
            readoutText = SongMonthlyChartModel.readout(for: slots[idx], playsUnavailable: playsUnavailable)
            readoutColor = Theme.textPrimary
        } else if let peakKey = peakMonthKey, let peak = slots.first(where: { $0.month == peakKey })?.entry {
            let playsWord = peak.plays == 1 ? "play" : "plays"
            readoutText = "Peak: \(SongsPresentation.monthTitle(peak.month)) · \(peak.plays) \(playsWord)"
            readoutColor = Theme.textTertiary
        } else {
            readoutText = ""
            readoutColor = Theme.textTertiary
        }
        if !readoutText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: FontSupport.monospacedDigit(size: 11, weight: .medium),
                .foregroundColor: readoutColor
            ]
            (readoutText as NSString).draw(at: NSPoint(x: 0, y: 0), withAttributes: attrs)
        }

        Theme.hairline.setFill()
        NSRect(x: area.minX, y: area.maxY, width: area.width, height: 1).fill()

        let entries = slots.compactMap(\.entry)
        let maxPlays = max(1, entries.map(\.plays).max() ?? 1)
        let maxMillis = max(1, entries.map(\.milliseconds).max() ?? 1)
        let slotWidth = area.width / CGFloat(slots.count)
        let gap = min(5, max(1.5, slotWidth * 0.22))
        let barWidth = max(3, min(28, slotWidth - gap))
        for (i, slot) in slots.enumerated() {
            let centerX = area.minX + (CGFloat(i) + 0.5) * slotWidth
            let isHovered = i == hoveredIndex
            guard let m = slot.entry else {
                // Month with no recorded row: a faint baseline tick keeps the
                // time axis honest without asserting a measured zero.
                (isHovered ? Theme.textTertiary : Theme.hairline).setFill()
                NSRect(x: centerX - barWidth * 0.5, y: area.maxY - 2, width: barWidth, height: 2).fill()
                continue
            }
            let activeMetric = playsUnavailable ? m.milliseconds > 0 : m.plays > 0
            let frac = playsUnavailable
                ? CGFloat(m.milliseconds) / CGFloat(maxMillis)
                : CGFloat(m.plays) / CGFloat(maxPlays)
            let h = activeMetric ? max(4, frac * (area.height - 2)) : 1
            let rect = NSRect(x: centerX - barWidth * 0.5, y: area.maxY - h, width: barWidth, height: h)
            let isPeak = m.month == peakMonthKey
            let color: NSColor
            if !activeMetric {
                color = Theme.surfaceSubtle
            } else if isHovered {
                color = Theme.raspberrySoft
            } else if isPeak {
                color = Theme.raspberry
            } else {
                color = Theme.raspberry.withAlphaComponent(0.42)
            }
            color.setFill()
            let radius = min(3, barWidth * 0.35)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }

        // January ticks below the baseline give long ranges a visible year rhythm.
        if slots.count > 12 {
            Theme.textTertiary.withAlphaComponent(0.5).setFill()
            for (i, slot) in slots.enumerated() where slot.month.hasSuffix("-01") && i > 0 {
                let x = area.minX + CGFloat(i) * slotWidth
                NSRect(x: x - 0.5, y: area.maxY + 1, width: 1, height: 3).fill()
            }
        }

        // Sparse month labels (first, middle if roomy, last).
        let labelIndices: [Int]
        if slots.count <= 2 {
            labelIndices = Array(slots.indices)
        } else {
            labelIndices = [0, slots.count / 2, slots.count - 1]
        }
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: FontSupport.system(size: 10, weight: .regular),
            .foregroundColor: Theme.textTertiary
        ]
        for (pos, idx) in labelIndices.enumerated() {
            let title = SongsPresentation.monthTitle(slots[idx].month)
            let size = (title as NSString).size(withAttributes: labelAttrs)
            let x: CGFloat
            if pos == 0 {
                x = 0
            } else if pos == labelIndices.count - 1 {
                x = max(0, area.maxX - size.width)
            } else {
                let centerX = area.minX + (CGFloat(idx) + 0.5) * slotWidth
                x = max(48, min(area.maxX - size.width - 48, centerX - size.width * 0.5))
            }
            (title as NSString).draw(at: NSPoint(x: x, y: area.maxY + 5), withAttributes: labelAttrs)
        }
    }
}
