import AppKit

// MARK: - Table cells

final class SongListCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SongListCellView")

    let titleLabel = NSTextField(labelWithString: "")
    let artistLabel = NSTextField(labelWithString: "")
    let metricsLabel = NSTextField(labelWithString: "")
    private let separator = NSView()
    private(set) var songID: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        titleLabel.font = InsightType.system(13.5, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        artistLabel.font = InsightType.system(12, .regular)
        artistLabel.textColor = InsightPalette.secondary
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metricsLabel.font = InsightType.digits(11.5, .medium)
        metricsLabel.textColor = InsightPalette.tertiary
        metricsLabel.alignment = .right
        metricsLabel.lineBreakMode = .byTruncatingTail
        metricsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        metricsLabel.setContentHuggingPriority(.required, for: .horizontal)

        separator.wantsLayer = true
        separator.layer?.backgroundColor = InsightPalette.borderSubtle.cgColor

        for view in [titleLabel, artistLabel, metricsLabel, separator] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricsLabel.leadingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),

            artistLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            artistLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricsLabel.leadingAnchor, constant: -10),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),

            metricsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            metricsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            metricsLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 82),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(song: SongRecord) {
        songID = song.id
        titleLabel.stringValue = song.title
        titleLabel.toolTip = song.title
        let artist = song.displayArtist ?? "Artist not listed"
        artistLabel.stringValue = artist
        artistLabel.toolTip = artist
        metricsLabel.stringValue = "\(Self.integer(song.totalPlays)) plays"
        metricsLabel.toolTip = "\(Self.integer(song.totalPlays)) plays · \(Self.integer(song.totalSkips)) skips · \(FormatSupport.formatDuration(milliseconds: song.totalMilliseconds))"
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(song.title), \(artist), \(song.totalPlays) plays, \(song.totalSkips) skips, \(FormatSupport.formatDuration(milliseconds: song.totalMilliseconds))")
    }

    private static func integer(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }
}

final class SongTableRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 4, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        (isEmphasized ? InsightPalette.violetSoft : InsightPalette.surfaceHover).setFill()
        path.fill()
        InsightPalette.violetBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

final class SongMonthCellView: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = InsightType.digits(12, .medium)
        label.textColor = InsightPalette.graphite
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ text: String, alignment: NSTextAlignment, color: NSColor = InsightPalette.graphite,
                   weight: NSFont.Weight = .medium) {
        label.stringValue = text
        label.alignment = alignment
        label.textColor = color
        label.font = alignment == .right ? InsightType.digits(12, weight) : InsightType.system(12, weight)
    }
}

// MARK: - Detail

final class SongDetailView: InsightSurfaceView, NSTableViewDataSource, NSTableViewDelegate {
    let titleLabel = NSTextField(labelWithString: "")
    let artistLabel = NSTextField(labelWithString: "")
    let summaryLabel = NSTextField(labelWithString: "")
    let monthsTitleLabel = NSTextField(labelWithString: "MONTH BY MONTH")
    let placeholderLabel = NSTextField(wrappingLabelWithString: "Select a song to see its month-by-month plays, skips and time.")
    let monthsEmptyLabel = NSTextField(wrappingLabelWithString: "No monthly plays recorded for this song.")
    let monthsTable = NSTableView()
    let monthsScroll = NSScrollView()
    private(set) var song: SongRecord?
    private(set) var displayedMonths: [SongMonth] = []

    private let headerStack = NSStackView()
    private let monthColumns = ["Month", "Plays", "Skips", "Time"]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cornerRadius = 14
        fillColor = InsightPalette.surfaceMuted
        borderColor = InsightPalette.borderSubtle
        shadowOpacity = 0

        titleLabel.font = InsightType.system(18, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        artistLabel.font = InsightType.system(13, .medium)
        artistLabel.textColor = InsightPalette.secondary
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        summaryLabel.font = InsightType.digits(11.5, .medium)
        summaryLabel.textColor = InsightPalette.violetDeep
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        monthsTitleLabel.attributedStringValue = NSAttributedString(string: "MONTH BY MONTH", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: InsightPalette.tertiary,
            .kern: 0.75
        ])

        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [titleLabel, artistLabel, summaryLabel, monthsTitleLabel] as [NSView] {
            headerStack.addArrangedSubview(view)
            view.widthAnchor.constraint(lessThanOrEqualTo: headerStack.widthAnchor).isActive = true
        }

        placeholderLabel.font = InsightType.system(12.5, .regular)
        placeholderLabel.textColor = InsightPalette.secondary
        placeholderLabel.alignment = .center
        placeholderLabel.maximumNumberOfLines = 0
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

        monthsEmptyLabel.font = InsightType.system(12.5, .regular)
        monthsEmptyLabel.textColor = InsightPalette.secondary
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

        for view in [headerStack, monthsScroll, monthsEmptyLabel, placeholderLabel] as [NSView] {
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            headerStack.topAnchor.constraint(equalTo: topAnchor, constant: 14),

            monthsScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            monthsScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            monthsScroll.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 8),
            monthsScroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),

            monthsEmptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            monthsEmptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            monthsEmptyLabel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 14),

            placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24)
        ])
        setAccessibilityLabel("Song detail")
        update(song: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func configureMonthsTable() {
        monthsTable.backgroundColor = .clear
        monthsTable.rowHeight = 29
        monthsTable.intercellSpacing = NSSize(width: 0, height: 0)
        monthsTable.selectionHighlightStyle = .none
        monthsTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        monthsTable.allowsColumnSelection = false
        monthsTable.headerView = NSTableHeaderView()
        monthsTable.dataSource = self
        monthsTable.delegate = self
        monthsTable.setAccessibilityLabel("Monthly song history")
        let widths: [CGFloat] = [112, 62, 62, 88]
        for (index, title) in monthColumns.enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("month-\(index)"))
            column.title = title
            column.width = widths[index]
            column.minWidth = index == 0 ? 80 : 52
            column.resizingMask = index == 0 ? .autoresizingMask : .userResizingMask
            monthsTable.addTableColumn(column)
        }
    }

    func update(song: SongRecord?) {
        self.song = song
        guard let song else {
            displayedMonths = []
            placeholderLabel.isHidden = false
            headerStack.isHidden = true
            monthsScroll.isHidden = true
            monthsEmptyLabel.isHidden = true
            monthsTable.reloadData()
            setAccessibilityLabel("Song detail. No song selected.")
            return
        }
        displayedMonths = song.monthsNewestFirst
        placeholderLabel.isHidden = true
        headerStack.isHidden = false
        titleLabel.stringValue = song.title
        titleLabel.toolTip = song.title
        let artist = song.displayArtist ?? "Artist not listed"
        artistLabel.stringValue = artist
        artistLabel.toolTip = artist
        let duration = FormatSupport.formatDuration(milliseconds: song.totalMilliseconds)
        let monthCount = displayedMonths.count
        summaryLabel.stringValue = "\(song.totalPlays) plays · \(song.totalSkips) skips · \(duration) · \(monthCount) \(monthCount == 1 ? "month" : "months")"
        let hasMonths = !displayedMonths.isEmpty
        monthsScroll.isHidden = !hasMonths
        monthsEmptyLabel.isHidden = hasMonths
        monthsTable.reloadData()
        setAccessibilityLabel("Song detail for \(song.title) by \(artist): \(summaryLabel.stringValue).")
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedMonths.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn,
              let index = monthsTable.tableColumns.firstIndex(of: tableColumn),
              displayedMonths.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("SongMonthCell-\(index)")
        let cell: SongMonthCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? SongMonthCellView {
            cell = reused
        } else {
            cell = SongMonthCellView()
            cell.identifier = identifier
        }
        let entry = displayedMonths[row]
        switch index {
        case 0:
            cell.configure(SongsPresentation.monthTitle(entry.month), alignment: .left,
                           color: InsightPalette.graphite, weight: .semibold)
        case 1:
            cell.configure("\(entry.plays)", alignment: .right)
        case 2:
            cell.configure("\(entry.skips)", alignment: .right, color: InsightPalette.secondary)
        default:
            cell.configure(FormatSupport.formatDuration(milliseconds: entry.milliseconds), alignment: .right)
        }
        return cell
    }
}

// MARK: - Adaptive body

final class SongExplorerBodyView: NSView {
    let listContainer: NSView
    let detailView: SongDetailView
    private(set) var isCompact = false
    private var heightConstraint: NSLayoutConstraint?

    init(listContainer: NSView, detailView: SongDetailView) {
        self.listContainer = listContainer
        self.detailView = detailView
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(listContainer)
        addSubview(detailView)
        let height = heightAnchor.constraint(equalToConstant: 360)
        heightConstraint = height
        height.isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    static let compactThreshold: CGFloat = 900
    static let horizontalHeight: CGFloat = 360
    static let compactListHeight: CGFloat = 218
    static let compactDetailHeight: CGFloat = 252
    static let gap: CGFloat = 12
    static let compactHeight = compactListHeight + gap + compactDetailHeight

    override func layout() {
        super.layout()
        let compact = bounds.width < Self.compactThreshold
        isCompact = compact
        let targetHeight = compact ? Self.compactHeight : Self.horizontalHeight
        if heightConstraint?.constant != targetHeight {
            heightConstraint?.constant = targetHeight
        }
        guard bounds.width > 0 else { return }
        if compact {
            let listWidth = bounds.width
            listContainer.frame = NSRect(x: 0, y: 0, width: listWidth, height: Self.compactListHeight)
            detailView.frame = NSRect(x: 0, y: Self.compactListHeight + Self.gap,
                                      width: listWidth, height: Self.compactDetailHeight)
        } else {
            let listWidth = floor((bounds.width - Self.gap) * 0.42)
            listContainer.frame = NSRect(x: 0, y: 0, width: listWidth, height: Self.horizontalHeight)
            detailView.frame = NSRect(x: listWidth + Self.gap, y: 0,
                                      width: bounds.width - listWidth - Self.gap, height: Self.horizontalHeight)
        }
    }
}

// MARK: - Song explorer

final class SongExplorerView: InsightSurfaceView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private(set) var archive: SongsArchive?
    let sourcePath: String?
    private(set) var index: SongExplorerIndex?
    private(set) var query: String = ""
    private(set) var sort: SongSort = .plays
    private(set) var displayedSongs: [SongRecord] = []
    private(set) var selectedSongID: String?

    let titleLabel = NSTextField(labelWithString: "Song explorer")
    let countLabel = NSTextField(labelWithString: "")
    let sourceLabel = NSTextField(labelWithString: "")
    let searchField = NSSearchField()
    let sortControl = NSSegmentedControl(
        labels: SongSort.allCases.map(\.title),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    let listTable = NSTableView()
    let listScroll = NSScrollView()
    let listEmptyLabel = NSTextField(wrappingLabelWithString: "")
    let detailView = SongDetailView()
    let bodyView: SongExplorerBodyView
    let emptyStateTitleLabel = NSTextField(labelWithString: "")
    let emptyStateMessageLabel = NSTextField(wrappingLabelWithString: "")
    let listContainer = NSView()
    private let emptyStateView = NSView()
    private let controlsRow = NSStackView()
    private let contentStack = NSStackView()
    private var isProgrammaticSelection = false
    private var hasBuiltContent = false

    init(archive: SongsArchive?, sourcePath: String?) {
        let normalized = archive.flatMap { SongsArchive.normalized($0) }
        self.archive = normalized
        self.sourcePath = sourcePath
        let body = SongExplorerBodyView(listContainer: listContainer, detailView: detailView)
        self.bodyView = body
        super.init(frame: .zero)
        cornerRadius = 16
        fillColor = InsightPalette.surface
        borderColor = InsightPalette.border
        shadowOpacity = 0.03
        setAccessibilityLabel("Song explorer")

        if let normalized {
            index = SongExplorerIndex(normalized.songs)
            buildContent()
            refreshResults(selectFirst: true)
        } else {
            let missing = archive == nil
            emptyStateTitleLabel.stringValue = missing ? "Song history not found" : "Song history unavailable"
            emptyStateMessageLabel.stringValue = missing
                ? "Place the private songs.json (schema version 1) beside dashboard.json to search every song and see month-by-month plays, skips and time."
                : "songs.json could not be read as schema version 1. Rebuild it with a valid through date, unique songs and valid monthly counts."
            buildEmptyState()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Construction

    private func configureHeader() {
        titleLabel.font = InsightType.system(16, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.font = InsightType.system(11.5, .medium)
        countLabel.textColor = InsightPalette.tertiary
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerLeft = NSStackView(views: [titleLabel, countLabel])
        headerLeft.orientation = .vertical
        headerLeft.alignment = .leading
        headerLeft.spacing = 2

        sourceLabel.font = InsightType.system(11, .regular)
        sourceLabel.textColor = InsightPalette.secondary
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sourceLabel.setAccessibilityLabel("Song explorer source")
        updateSourceLabel()
    }

    private func updateSourceLabel() {
        guard let archive else { return }
        sourceLabel.stringValue = SongsPresentation.sourceSummary(
            sourcePath: sourcePath,
            through: archive.through,
            songCount: archive.songs.count
        )
        sourceLabel.toolTip = sourcePath.map {
            "\($0)\n\(SongsArchive.fileName) in the same folder · all songs with monthly plays, skips and time"
        }
    }

    private func configureSearchAndSort() {
        searchField.placeholderString = "Search all songs & artists"
        searchField.controlSize = .regular
        searchField.font = InsightType.system(12.5, .regular)
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        searchField.toolTip = "Search every song title and artist in songs.json, beyond the top 100"
        searchField.setAccessibilityLabel("Search all songs and artists")
        searchField.setAccessibilityHelp("Filters every song in songs.json by title and artist. Press Escape or use the clear button to restore all songs.")
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        sortControl.target = self
        sortControl.action = #selector(sortChanged(_:))
        sortControl.segmentStyle = .rounded
        sortControl.controlSize = .regular
        sortControl.font = InsightType.system(11.5, .medium)
        sortControl.selectedSegmentBezelColor = InsightPalette.violet
        sortControl.selectedSegment = sort.rawValue
        sortControl.setAccessibilityLabel("Sort all songs")
        for (index, option) in SongSort.allCases.enumerated() {
            sortControl.setWidth(56, forSegment: index)
            sortControl.setToolTip("Sort all matching songs by \(option.title.lowercased())", forSegment: index)
        }
        sortControl.setContentHuggingPriority(.required, for: .horizontal)
        sortControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = 12
        controlsRow.addArrangedSubview(searchField)
        controlsRow.addArrangedSubview(sortControl)
    }

    private func configureList() {
        listContainer.wantsLayer = true
        listContainer.layer?.cornerRadius = 12
        listContainer.layer?.backgroundColor = InsightPalette.surface.cgColor
        listContainer.layer?.borderColor = InsightPalette.borderSubtle.cgColor
        listContainer.layer?.borderWidth = 1

        listTable.backgroundColor = .clear
        listTable.rowHeight = 56
        listTable.intercellSpacing = NSSize(width: 0, height: 0)
        listTable.selectionHighlightStyle = .regular
        listTable.allowsMultipleSelection = false
        listTable.allowsEmptySelection = true
        listTable.headerView = nil
        listTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        listTable.setAccessibilityLabel("Songs")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("song"))
        column.title = "Song"
        column.width = 360
        column.minWidth = 180
        column.resizingMask = .autoresizingMask
        listTable.addTableColumn(column)
        listTable.dataSource = self
        listTable.delegate = self

        listScroll.drawsBackground = false
        listScroll.borderType = .noBorder
        listScroll.hasVerticalScroller = true
        listScroll.hasHorizontalScroller = false
        listScroll.autohidesScrollers = true
        listScroll.documentView = listTable
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listContainer.addSubview(listScroll)

        listEmptyLabel.font = InsightType.system(12.5, .regular)
        listEmptyLabel.textColor = InsightPalette.secondary
        listEmptyLabel.alignment = .center
        listEmptyLabel.maximumNumberOfLines = 0
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        listContainer.addSubview(listEmptyLabel)

        NSLayoutConstraint.activate([
            listScroll.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
            listScroll.topAnchor.constraint(equalTo: listContainer.topAnchor),
            listScroll.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor),
            listEmptyLabel.centerYAnchor.constraint(equalTo: listContainer.centerYAnchor),
            listEmptyLabel.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor, constant: 22),
            listEmptyLabel.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor, constant: -22)
        ])
    }

    private func buildContent() {
        hasBuiltContent = true
        configureHeader()
        configureSearchAndSort()
        configureList()

        let fullStack = NSStackView(views: [titleLabel, countLabel, controlsRow, sourceLabel, bodyView])
        fullStack.orientation = .vertical
        fullStack.alignment = .leading
        fullStack.spacing = 8
        fullStack.translatesAutoresizingMaskIntoConstraints = false
        // Title, count and source remain leading; controls and body fill the card.
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        countLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sourceLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(fullStack)
        NSLayoutConstraint.activate([
            fullStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            fullStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            fullStack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            fullStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            controlsRow.widthAnchor.constraint(equalTo: fullStack.widthAnchor),
            bodyView.widthAnchor.constraint(equalTo: fullStack.widthAnchor),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            searchField.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func buildEmptyState() {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyStateView)
        titleLabel.font = InsightType.system(16, .semibold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(titleLabel)

        let icon = NSImageView(image: NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)!)
        icon.contentTintColor = InsightPalette.violet
        icon.symbolConfiguration = .init(pointSize: 20, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false

        emptyStateTitleLabel.font = InsightType.system(16, .semibold)
        emptyStateTitleLabel.textColor = InsightPalette.graphite
        emptyStateTitleLabel.lineBreakMode = .byWordWrapping
        emptyStateTitleLabel.maximumNumberOfLines = 0
        emptyStateTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyStateMessageLabel.font = InsightType.system(12.5, .regular)
        emptyStateMessageLabel.textColor = InsightPalette.secondary
        emptyStateMessageLabel.maximumNumberOfLines = 0
        emptyStateMessageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let pathLabel = NSTextField(labelWithString: "analysis/local/songs.json")
        pathLabel.font = InsightType.digits(12, .semibold)
        pathLabel.textColor = InsightPalette.graphite
        pathLabel.isSelectable = true
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setAccessibilityLabel("Expected path \(pathLabel.stringValue)")

        let stack = NSStackView(views: [icon, emptyStateTitleLabel, emptyStateMessageLabel, pathLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(stack)
        NSLayoutConstraint.activate([
            emptyStateView.leadingAnchor.constraint(equalTo: leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: trailingAnchor),
            emptyStateView.topAnchor.constraint(equalTo: topAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: bottomAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 18),
            titleLabel.topAnchor.constraint(equalTo: emptyStateView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: emptyStateView.bottomAnchor, constant: -18),
            emptyStateTitleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            emptyStateMessageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    // MARK: Filtering and selection

    func setSearchQuery(_ value: String) {
        if searchField.stringValue != value {
            searchField.stringValue = value
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != trimmed else { return }
        query = trimmed
        refreshResults(selectFirst: false)
    }

    @objc func clearSearch() {
        setSearchQuery("")
    }

    func setSort(_ newSort: SongSort) {
        guard sort != newSort || sortControl.selectedSegment != newSort.rawValue else { return }
        sort = newSort
        sortControl.selectedSegment = newSort.rawValue
        refreshResults(selectFirst: false)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        setSearchQuery(field.stringValue)
    }

    @objc func searchChanged(_ sender: NSSearchField) {
        setSearchQuery(sender.stringValue)
    }

    @objc private func sortChanged(_ sender: NSSegmentedControl) {
        guard let option = SongSort(rawValue: sender.selectedSegment) else { return }
        setSort(option)
    }

    private func refreshResults(selectFirst: Bool) {
        guard hasBuiltContent, let index else { return }
        displayedSongs = index.results(query: query, sort: sort)
        let total = index.songs.count

        if query.isEmpty {
            countLabel.stringValue = "\(total) \(total == 1 ? "song" : "songs") · all songs, beyond top 100"
        } else {
            countLabel.stringValue = "\(displayedSongs.count) of \(total) \(total == 1 ? "song" : "songs")"
        }

        listTable.reloadData()
        if displayedSongs.isEmpty {
            if total == 0 {
                listEmptyLabel.stringValue = "No songs recorded yet."
            } else {
                listEmptyLabel.stringValue = "No songs match \"\(query)\". Search titles and artists across all \(total) songs."
            }
            listEmptyLabel.isHidden = false
            selectedSongID = nil
            detailView.update(song: nil)
            updateExplorerAccessibility()
            return
        }
        listEmptyLabel.isHidden = true

        let row: Int
        if !selectFirst, let selectedSongID,
           let existing = displayedSongs.firstIndex(where: { $0.id == selectedSongID }) {
            row = existing
        } else {
            row = 0
        }
        isProgrammaticSelection = true
        listTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        listTable.scrollRowToVisible(row)
        isProgrammaticSelection = false
        let song = displayedSongs[row]
        selectedSongID = song.id
        detailView.update(song: song)
        updateExplorerAccessibility()
    }

    private func updateExplorerAccessibility() {
        let selection = displayedSongs.first(where: { $0.id == selectedSongID })
        let selectionText = selection.map { "Selected \($0.title)." } ?? "No song selected."
        setAccessibilityLabel("Song explorer. \(countLabel.stringValue). \(selectionText)")
    }

    // MARK: NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === listTable { return displayedSongs.count }
        return detailView.displayedMonths.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === listTable, displayedSongs.indices.contains(row) else { return nil }
        let cell: SongListCellView
        if let reused = tableView.makeView(withIdentifier: SongListCellView.identifier, owner: self) as? SongListCellView {
            cell = reused
        } else {
            cell = SongListCellView()
            cell.identifier = SongListCellView.identifier
        }
        cell.configure(song: displayedSongs[row])
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard tableView === listTable else { return nil }
        return SongTableRowView()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection,
              let table = notification.object as? NSTableView, table === listTable else { return }
        let row = listTable.selectedRow
        guard displayedSongs.indices.contains(row) else {
            selectedSongID = nil
            detailView.update(song: nil)
            updateExplorerAccessibility()
            return
        }
        let song = displayedSongs[row]
        selectedSongID = song.id
        detailView.update(song: song)
        updateExplorerAccessibility()
    }

    // MARK: Adaptivity

    override func layout() {
        super.layout()
        if hasBuiltContent {
            // Keep the table's single column filling the card width after the
            // adaptive body switches between side-by-side and stacked layouts.
            listTable.sizeLastColumnToFit()
        }
    }
}
