import AppKit

/// Shared month-by-month plays, skips, and listening-time table used by both
/// the Songs Explorer inspector card (`SongDetailView`) and the two-column
/// editorial Song Detail page (`SongDetailPageView`).
final class SongMonthlyTableView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let monthsTitleLabel = NSTextField(labelWithString: "MONTH BY MONTH")
    let monthsEmptyLabel = NSTextField(wrappingLabelWithString: "No monthly plays recorded for this song.")
    let monthsTable = NSTableView()
    let monthsScroll = NSScrollView()

    private let tableHeaderRow = NSView()
    private let tableHeaderLine = NSView()

    private(set) var displayedMonths: [SongMonth] = []
    private var maxMonthPlays: Int = 0
    private var peakMonthKey: String?
    private var lastTableFitWidth: CGFloat = -1

    /// - Parameters:
    ///   - contentInset: Leading/trailing inset for section title and empty state.
    ///   - tableInset: Leading/trailing inset for the table header row and scroll view
    ///     (e.g. `14` inside a padded card, `-4` in an edge-aligned editorial column to
    ///     line row text up with the `0` leading edge).
    init(contentInset: CGFloat = 18, tableInset: CGFloat = 14) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        monthsTitleLabel.attributedStringValue = NSAttributedString(string: "MONTH BY MONTH", attributes: [
            .font: Typography.system(9.5, .semibold),
            .foregroundColor: Theme.mutedInk,
            .kern: 0.75
        ])
        monthsTitleLabel.translatesAutoresizingMaskIntoConstraints = false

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

        for view in [monthsTitleLabel, tableHeaderRow, monthsScroll, monthsEmptyLabel] as [NSView] {
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            monthsTitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: contentInset),
            monthsTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -contentInset),
            monthsTitleLabel.topAnchor.constraint(equalTo: topAnchor),

            tableHeaderRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: tableInset),
            tableHeaderRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -tableInset),
            tableHeaderRow.topAnchor.constraint(equalTo: monthsTitleLabel.bottomAnchor, constant: 6),
            tableHeaderRow.heightAnchor.constraint(equalToConstant: 20),

            monthsScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: tableInset),
            monthsScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -tableInset),
            monthsScroll.topAnchor.constraint(equalTo: tableHeaderRow.bottomAnchor, constant: 2),
            monthsScroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            monthsEmptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: contentInset),
            monthsEmptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -contentInset),
            monthsEmptyLabel.topAnchor.constraint(equalTo: monthsTitleLabel.bottomAnchor, constant: 10),
            monthsEmptyLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])

        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Updates displayed monthly rows for `song`. Returns `true` when the
    /// multi-month table (2+ months) is active.
    @discardableResult
    func update(song: SongRecord?, peakEntry: SongMonth? = nil) -> Bool {
        guard let song else {
            displayedMonths = []
            maxMonthPlays = 0
            peakMonthKey = nil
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
        maxMonthPlays = resolvedPeak?.plays ?? 0
        peakMonthKey = (resolvedPeak?.plays ?? 0) > 0 ? resolvedPeak?.month : nil

        let showMonthTable = displayedMonths.count >= 2
        monthsTitleLabel.isHidden = !showMonthTable
        tableHeaderRow.isHidden = !showMonthTable
        monthsScroll.isHidden = !showMonthTable
        monthsEmptyLabel.isHidden = !displayedMonths.isEmpty

        monthsTable.reloadData()
        monthsTable.sizeLastColumnToFit()
        return showMonthTable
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
            isLast: row == displayedMonths.count - 1
        )
        return rowView
    }
}
