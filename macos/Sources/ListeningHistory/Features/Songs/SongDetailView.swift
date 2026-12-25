import AppKit
import QuartzCore

// MARK: - Detail

final class SongDetailView: InsightSurfaceView, NSTableViewDataSource, NSTableViewDelegate {
    let cover = AlbumArtView(cornerStyle: .rounded(radius: 8))
    var covers: CoverLibrary?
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
    private(set) var behaviorArchive: SongBehaviorArchive?
    private(set) var behaviorLoadState: SongBehaviorLoadResult = .missing
    private(set) var behaviorHeatmap: SongBehaviorHeatmap?
    private(set) var behaviorMode: SongBehaviorHeatmapMode = .plays
    private(set) var behaviorSummaryText: String = ""
    let behaviorSummaryLabel = NSTextField(labelWithString: "")
    let behaviorCaptionLabel = NSTextField(labelWithString: "")
    let behaviorModeControl = SongBehaviorModeControl()
    let behaviorHeatmapView = SongBehaviorHeatmapView()
    let openHistoryButton = InsightActionButton(title: "View all history", symbolName: "clock.arrow.circlepath", style: .quiet)
    var showsOpenHistoryAction = true {
        didSet {
            let show = showsOpenHistoryAction && song != nil
            openHistoryButton.isHidden = !show
            openHistoryButton.isEnabled = show
        }
    }
    var onOpenHistory: ((SongRecord) -> Void)?
    var onOpenArtist: (() -> Void)?
    var isFlatEditorial = false {
        didSet {
            if oldValue != isFlatEditorial { applyEditorialStyle() }
        }
    }
    var isCompactEditorial = false {
        didSet {
            if oldValue != isCompactEditorial && isFlatEditorial { applyEditorialStyle() }
        }
    }
    var expandsPatternsByDefault = false
    var hidesPatternsSection = false
    var hidesSingleMonthSummary = false
    let artistButton = HomeLinkButton(title: "", target: nil, action: nil)
    let singleMonthSummaryLabel = NSTextField(wrappingLabelWithString: "")
    private let patternsHeadingLabel = NSTextField(labelWithString: "Listening patterns")
    private var coverSizeConstraint: NSLayoutConstraint?
    private var headerLeadingConstraint: NSLayoutConstraint?
    private var headerTrailingConstraint: NSLayoutConstraint?
    private var headerTopConstraint: NSLayoutConstraint?
    private var monthsTitleLeadingConstraint: NSLayoutConstraint?
    private var tableHeaderLeadingConstraint: NSLayoutConstraint?
    private var tableHeaderTrailingConstraint: NSLayoutConstraint?
    private var monthsScrollLeadingConstraint: NSLayoutConstraint?
    private var monthsScrollTrailingConstraint: NSLayoutConstraint?
    private var singleMonthLeadingConstraint: NSLayoutConstraint?
    private var singleMonthTrailingConstraint: NSLayoutConstraint?
    let behaviorDisclosure = NSButton(title: "", target: nil, action: nil)
    private let patternsRow = NSStackView()
    let behaviorSection = NSView()
    var onPatternsHeightChange: ((CGFloat) -> Void)?
    private var behaviorHeightConstraint: NSLayoutConstraint?
    private var behaviorLegendText = ""

    private let headerStack = NSStackView()
    private let highlightsRow = NSStackView()
    private let peakChip = InsightBadgeLabel(
        text: "",
        textColor: InsightPalette.violetDeep,
        background: ExplorerTone.peakPill,
        font: InsightType.system(10.5, .semibold),
        horizontalInset: 8, verticalInset: 3
    )
    private let firstHeardChip = InsightBadgeLabel(
        text: "",
        textColor: ExplorerTone.secondaryInk,
        background: ExplorerTone.neutralPill,
        font: InsightType.system(10.5, .medium),
        horizontalInset: 8, verticalInset: 3
    )
    private let tableHeaderRow = NSView()
    private let tableHeaderLine = NSView()
    private var maxMonthPlays: Int = 0
    private var peakMonthKey: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Border-light tonal inset (no nested outer box border).
        cornerRadius = 14
        fillColor = ExplorerTone.detailSurface
        borderColor = .clear
        borderWidth = 0
        shadowOpacity = 0

        titleLabel.font = InsightType.system(19, .bold)
        titleLabel.textColor = InsightPalette.graphite
        titleLabel.usesSingleLineMode = false
        titleLabel.cell?.wraps = true
        titleLabel.cell?.isScrollable = false
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        artistLabel.font = InsightType.system(13, .medium)
        artistLabel.textColor = ExplorerTone.secondaryInk
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        artistButton.isBordered = false
        artistButton.alignment = .left
        artistButton.font = FontSupport.system(size: 14, weight: .medium)
        artistButton.contentTintColor = Theme.raspberryDeep
        artistButton.focusRingType = .exterior
        artistButton.target = self
        artistButton.action = #selector(openArtistClicked)
        artistButton.isHidden = true
        artistButton.cell?.lineBreakMode = .byTruncatingTail
        artistButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        singleMonthSummaryLabel.font = FontSupport.system(size: 12, weight: .regular)
        singleMonthSummaryLabel.textColor = Theme.textTertiary
        singleMonthSummaryLabel.maximumNumberOfLines = 2
        singleMonthSummaryLabel.lineBreakMode = .byWordWrapping
        singleMonthSummaryLabel.isHidden = true
        singleMonthSummaryLabel.translatesAutoresizingMaskIntoConstraints = false

        patternsHeadingLabel.font = FontSupport.system(size: 14.5, weight: .semibold)
        patternsHeadingLabel.textColor = Theme.textPrimary
        patternsHeadingLabel.isHidden = true
        patternsHeadingLabel.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = InsightType.digits(12, .semibold)
        summaryLabel.textColor = InsightPalette.violetDeep
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        highlightsRow.orientation = .horizontal
        highlightsRow.alignment = .centerY
        highlightsRow.spacing = 6
        highlightsRow.addArrangedSubview(peakChip)
        highlightsRow.addArrangedSubview(firstHeardChip)

        monthsTitleLabel.attributedStringValue = NSAttributedString(string: "MONTH BY MONTH", attributes: [
            .font: InsightType.system(9.5, .semibold),
            .foregroundColor: ExplorerTone.mutedInk,
            .kern: 0.75
        ])

        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        cover.setAccessibilityElement(false)
        let identity = NSStackView(views: [titleLabel, artistLabel, artistButton])
        identity.orientation = .vertical
        identity.alignment = .leading
        identity.spacing = 3
        let heading = NSStackView(views: [cover, identity])
        heading.alignment = .centerY
        heading.spacing = 14
        let coverSize = cover.widthAnchor.constraint(equalToConstant: 46)
        coverSizeConstraint = coverSize
        NSLayoutConstraint.activate([
            coverSize,
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            titleLabel.widthAnchor.constraint(equalTo: identity.widthAnchor),
            artistLabel.widthAnchor.constraint(lessThanOrEqualTo: identity.widthAnchor),
            artistButton.widthAnchor.constraint(lessThanOrEqualTo: identity.widthAnchor)
        ])
        for view in [heading, summaryLabel, highlightsRow] as [NSView] {
            headerStack.addArrangedSubview(view)
            if view === heading {
                view.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
            } else {
                view.widthAnchor.constraint(lessThanOrEqualTo: headerStack.widthAnchor).isActive = true
            }
        }
        headerStack.setCustomSpacing(8, after: summaryLabel)
        headerStack.setCustomSpacing(10, after: highlightsRow)

        openHistoryButton.target = self
        openHistoryButton.action = #selector(openHistoryClicked)
        openHistoryButton.isHidden = true
        openHistoryButton.isEnabled = false
        openHistoryButton.toolTip = "Open this song's all-history detail page"
        openHistoryButton.setAccessibilityLabel("View all history for selected song")
        openHistoryButton.setAccessibilityHelp("Opens the all-history detail browser for the selected song without changing search, selection or scroll position.")
        headerStack.addArrangedSubview(openHistoryButton)
        behaviorDisclosure.bezelStyle = .disclosure
        behaviorDisclosure.setButtonType(.pushOnPushOff)
        behaviorDisclosure.target = self
        behaviorDisclosure.action = #selector(togglePatterns)
        behaviorDisclosure.state = .off
        behaviorDisclosure.setAccessibilityLabel("Listening patterns")
        let patternsLabel = NSButton(title: "Listening patterns", target: behaviorDisclosure,
                                     action: #selector(NSButton.performClick(_:)))
        patternsLabel.isBordered = false
        patternsLabel.font = InsightType.system(12, .medium)
        patternsLabel.setAccessibilityElement(false)
        patternsRow.spacing = 4
        patternsRow.addArrangedSubview(behaviorDisclosure)
        patternsRow.addArrangedSubview(patternsLabel)
        headerStack.addArrangedSubview(patternsRow)
        headerStack.addArrangedSubview(patternsHeadingLabel)
        headerStack.setCustomSpacing(6, after: patternsHeadingLabel)
        headerStack.addArrangedSubview(behaviorSection)
        behaviorSection.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true

        behaviorSummaryLabel.font = InsightType.digits(11.5, .semibold)
        behaviorSummaryLabel.textColor = InsightPalette.graphite
        behaviorSummaryLabel.lineBreakMode = .byTruncatingTail
        behaviorSummaryLabel.maximumNumberOfLines = 1
        behaviorSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        behaviorSummaryLabel.setAccessibilityLabel("Song behavior summary")

        behaviorCaptionLabel.font = InsightType.system(10, .regular)
        behaviorCaptionLabel.textColor = ExplorerTone.mutedInk
        behaviorCaptionLabel.lineBreakMode = .byTruncatingTail
        behaviorCaptionLabel.maximumNumberOfLines = 1
        behaviorCaptionLabel.translatesAutoresizingMaskIntoConstraints = false

        behaviorModeControl.onChange = { [weak self] mode in
            self?.setBehaviorMode(mode)
        }
        behaviorModeControl.translatesAutoresizingMaskIntoConstraints = false
        behaviorHeatmapView.translatesAutoresizingMaskIntoConstraints = false
        behaviorHeatmapView.setAccessibilityRole(.image)
        behaviorHeatmapView.onHover = { [weak self] cell in
            self?.showBehaviorHover(cell)
        }
        let heightConstraint = behaviorHeatmapView.heightAnchor.constraint(equalToConstant: 60)
        behaviorHeightConstraint = heightConstraint
        behaviorSection.translatesAutoresizingMaskIntoConstraints = false
        for view in [behaviorSummaryLabel, behaviorModeControl, behaviorHeatmapView, behaviorCaptionLabel] as [NSView] {
            behaviorSection.addSubview(view)
        }
        NSLayoutConstraint.activate([
            behaviorSummaryLabel.leadingAnchor.constraint(equalTo: behaviorSection.leadingAnchor),
            behaviorSummaryLabel.trailingAnchor.constraint(equalTo: behaviorSection.trailingAnchor),
            behaviorSummaryLabel.topAnchor.constraint(equalTo: behaviorSection.topAnchor),

            behaviorModeControl.leadingAnchor.constraint(equalTo: behaviorSection.leadingAnchor),
            behaviorModeControl.topAnchor.constraint(equalTo: behaviorSummaryLabel.bottomAnchor, constant: 6),
            behaviorModeControl.trailingAnchor.constraint(lessThanOrEqualTo: behaviorSection.trailingAnchor),

            behaviorHeatmapView.leadingAnchor.constraint(equalTo: behaviorSection.leadingAnchor),
            behaviorHeatmapView.trailingAnchor.constraint(equalTo: behaviorSection.trailingAnchor),
            behaviorHeatmapView.topAnchor.constraint(equalTo: behaviorModeControl.bottomAnchor, constant: 3),
            heightConstraint,

            behaviorCaptionLabel.leadingAnchor.constraint(equalTo: behaviorSection.leadingAnchor),
            behaviorCaptionLabel.trailingAnchor.constraint(equalTo: behaviorSection.trailingAnchor),
            behaviorCaptionLabel.topAnchor.constraint(equalTo: behaviorHeatmapView.bottomAnchor, constant: 3),
            behaviorCaptionLabel.bottomAnchor.constraint(equalTo: behaviorSection.bottomAnchor)
        ])

        // Custom aligned column header strip matching row alignments exactly.
        buildTableHeader()

        placeholderLabel.font = InsightType.system(12.5, .regular)
        placeholderLabel.textColor = ExplorerTone.secondaryInk
        placeholderLabel.alignment = .center
        placeholderLabel.maximumNumberOfLines = 0
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

        monthsEmptyLabel.font = InsightType.system(12.5, .regular)
        monthsEmptyLabel.textColor = ExplorerTone.secondaryInk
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

        for view in [headerStack, singleMonthSummaryLabel, monthsTitleLabel, tableHeaderRow, monthsScroll, monthsEmptyLabel, placeholderLabel] as [NSView] {
            addSubview(view)
        }
        monthsTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        let headerLead = headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18)
        let headerTrail = headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18)
        let headerTop = headerStack.topAnchor.constraint(equalTo: topAnchor, constant: 16)
        let monthsLead = monthsTitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18)
        let tableLead = tableHeaderRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        let tableTrail = tableHeaderRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        let scrollLead = monthsScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        let scrollTrail = monthsScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        let singleLead = singleMonthSummaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18)
        let singleTrail = singleMonthSummaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18)
        headerLeadingConstraint = headerLead
        headerTrailingConstraint = headerTrail
        headerTopConstraint = headerTop
        monthsTitleLeadingConstraint = monthsLead
        tableHeaderLeadingConstraint = tableLead
        tableHeaderTrailingConstraint = tableTrail
        monthsScrollLeadingConstraint = scrollLead
        monthsScrollTrailingConstraint = scrollTrail
        singleMonthLeadingConstraint = singleLead
        singleMonthTrailingConstraint = singleTrail

        NSLayoutConstraint.activate([
            headerLead,
            headerTrail,
            headerTop,

            singleLead,
            singleTrail,
            singleMonthSummaryLabel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 10),
            singleMonthSummaryLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),

            monthsLead,
            monthsTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            monthsTitleLabel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 12),

            tableLead,
            tableTrail,
            tableHeaderRow.topAnchor.constraint(equalTo: monthsTitleLabel.bottomAnchor, constant: 6),
            tableHeaderRow.heightAnchor.constraint(equalToConstant: 20),

            scrollLead,
            scrollTrail,
            monthsScroll.topAnchor.constraint(equalTo: tableHeaderRow.bottomAnchor, constant: 2),
            monthsScroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),

            monthsEmptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            monthsEmptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            monthsEmptyLabel.topAnchor.constraint(equalTo: monthsTitleLabel.bottomAnchor, constant: 10),

            placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28)
        ])
        setAccessibilityLabel("Song detail")
        update(song: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func openHistoryClicked() {
        guard let song else { return }
        onOpenHistory?(song)
    }

    @objc private func openArtistClicked() {
        onOpenArtist?()
    }

    private func applyEditorialStyle() {
        if isFlatEditorial {
            cornerRadius = 0
            fillColor = .clear
            borderColor = .clear
            borderWidth = 0
            shadowOpacity = 0
            coverSizeConstraint?.constant = isCompactEditorial ? 72 : 88
            titleLabel.font = FontSupport.system(size: isCompactEditorial ? 20 : 24, weight: .bold)
            titleLabel.textColor = Theme.textPrimary
            summaryLabel.font = FontSupport.monospacedDigit(size: 13, weight: .medium)
            summaryLabel.textColor = Theme.textSecondary
            headerLeadingConstraint?.constant = 0
            headerTrailingConstraint?.constant = 0
            headerTopConstraint?.constant = 0
            monthsTitleLeadingConstraint?.constant = 0
            tableHeaderLeadingConstraint?.constant = -4
            tableHeaderTrailingConstraint?.constant = 4
            monthsScrollLeadingConstraint?.constant = -4
            monthsScrollTrailingConstraint?.constant = 4
            singleMonthLeadingConstraint?.constant = 0
            singleMonthTrailingConstraint?.constant = 0
        } else {
            cornerRadius = 14
            fillColor = ExplorerTone.detailSurface
            borderColor = .clear
            borderWidth = 0
            shadowOpacity = 0
            coverSizeConstraint?.constant = 46
            titleLabel.font = InsightType.system(19, .bold)
            titleLabel.textColor = InsightPalette.graphite
            summaryLabel.font = InsightType.digits(12, .semibold)
            summaryLabel.textColor = InsightPalette.violetDeep
            headerLeadingConstraint?.constant = 18
            headerTrailingConstraint?.constant = -18
            headerTopConstraint?.constant = 16
            monthsTitleLeadingConstraint?.constant = 18
            tableHeaderLeadingConstraint?.constant = 14
            tableHeaderTrailingConstraint?.constant = -14
            monthsScrollLeadingConstraint?.constant = 14
            monthsScrollTrailingConstraint?.constant = -14
            singleMonthLeadingConstraint?.constant = 18
            singleMonthTrailingConstraint?.constant = -18
        }
        refreshAppearance()
    }

    private func buildTableHeader() {
        tableHeaderRow.translatesAutoresizingMaskIntoConstraints = false

        func headerLabel(_ text: String, alignment: NSTextAlignment) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            label.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
                .font: InsightType.system(9.5, .semibold),
                .foregroundColor: ExplorerTone.mutedInk,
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

    override func refreshAppearance() {
        super.refreshAppearance()
        tableHeaderLine.layer?.backgroundColor = resolvedCGColor(ExplorerTone.hairline.withAlphaComponent(0.75))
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

    func update(song: SongRecord?) {
        let changed = self.song?.id != song?.id
        self.song = song
        if changed {
            cover.display(using: covers, id: song?.id, title: song?.title, artist: song?.displayArtist)
        }
        guard let song else {
            displayedMonths = []
            maxMonthPlays = 0
            peakMonthKey = nil
            placeholderLabel.isHidden = false
            headerStack.isHidden = true
            openHistoryButton.isHidden = true
            openHistoryButton.isEnabled = false
            openHistoryButton.setAccessibilityLabel("View all history for selected song")
            patternsRow.isHidden = true
            patternsHeadingLabel.isHidden = true
            behaviorDisclosure.isHidden = true
            behaviorSection.isHidden = true
            singleMonthSummaryLabel.isHidden = true
            artistButton.isHidden = true
            onPatternsHeightChange?(0)
            monthsTitleLabel.isHidden = true
            tableHeaderRow.isHidden = true
            monthsScroll.isHidden = true
            monthsEmptyLabel.isHidden = true
            monthsTable.reloadData()
            setAccessibilityLabel("Song detail. No song selected.")
            return
        }
        displayedMonths = song.monthsNewestFirst
        let peakEntry = song.months.max { lhs, rhs in
            if lhs.plays != rhs.plays { return lhs.plays < rhs.plays }
            if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds < rhs.milliseconds }
            return lhs.month < rhs.month
        }
        maxMonthPlays = peakEntry?.plays ?? 0
        peakMonthKey = (peakEntry?.plays ?? 0) > 0 ? peakEntry?.month : nil

        placeholderLabel.isHidden = true
        headerStack.isHidden = false
        openHistoryButton.isHidden = !showsOpenHistoryAction
        openHistoryButton.isEnabled = showsOpenHistoryAction
        openHistoryButton.setAccessibilityLabel(showsOpenHistoryAction ? "View all history for \(song.title)" : "View all history for selected song")
        titleLabel.stringValue = song.title
        titleLabel.toolTip = song.title
        let artist = song.displayArtist ?? "Artist not listed"
        artistLabel.stringValue = artist
        artistLabel.textColor = song.displayArtist == nil ? ExplorerTone.mutedInk : ExplorerTone.secondaryInk
        let showArtistLink = isFlatEditorial && onOpenArtist != nil && song.displayArtist != nil
        artistLabel.isHidden = showArtistLink
        artistButton.isHidden = !showArtistLink
        if showArtistLink {
            artistButton.title = artist
            artistButton.setAccessibilityLabel("View artist \(artist)")
        }
        let duration = FormatSupport.formatDuration(milliseconds: song.totalMilliseconds)
        let monthCount = displayedMonths.count
        if isFlatEditorial {
            summaryLabel.stringValue = "\(song.totalPlays) \(song.totalPlays == 1 ? "play" : "plays") · \(duration) · \(song.totalSkips) \(song.totalSkips == 1 ? "skip" : "skips")"
        } else {
            summaryLabel.stringValue = "\(song.totalPlays) \(song.totalPlays == 1 ? "play" : "plays") · \(song.totalSkips) \(song.totalSkips == 1 ? "skip" : "skips") · \(duration) · \(monthCount) \(monthCount == 1 ? "month" : "months")"
        }

        // Subtle rediscovery highlights derived strictly from recorded monthly rows.
        if let peak = peakEntry, peak.plays > 0 {
            peakChip.text = "Peak \(SongsPresentation.monthTitle(peak.month)) · \(peak.plays) \(peak.plays == 1 ? "play" : "plays")"
            peakChip.isHidden = false
        } else {
            peakChip.isHidden = true
        }
        if let earliest = song.months.first {
            firstHeardChip.text = "First seen \(SongsPresentation.monthTitle(earliest.month))"
            firstHeardChip.isHidden = false
        } else {
            firstHeardChip.isHidden = true
        }
        // Only show pills when rendering the multi-month table; single-month songs use a quiet summary line.
        let showMonthTable = displayedMonths.count >= 2
        highlightsRow.isHidden = !showMonthTable || (peakChip.isHidden && firstHeardChip.isHidden) || isFlatEditorial

        monthsTitleLabel.isHidden = !showMonthTable
        tableHeaderRow.isHidden = !showMonthTable
        monthsScroll.isHidden = !showMonthTable
        monthsEmptyLabel.isHidden = !displayedMonths.isEmpty
        if !showMonthTable && !displayedMonths.isEmpty && !hidesSingleMonthSummary {
            let monthName = SongsPresentation.monthTitle(displayedMonths[0].month)
            let playsText = "\(song.totalPlays) \(song.totalPlays == 1 ? "play" : "plays")"
            singleMonthSummaryLabel.stringValue = "First seen \(monthName) · Peak \(monthName) · \(playsText)"
            singleMonthSummaryLabel.isHidden = false
        } else {
            singleMonthSummaryLabel.isHidden = true
        }
        updateBehaviorSection()
        monthsTable.reloadData()
        monthsTable.sizeLastColumnToFit()
        setAccessibilityLabel("Song detail for \(song.title) by \(artist): \(summaryLabel.stringValue).")

        if changed, window?.isVisible == true, !Motion.systemReduceMotion {
            Motion.pulse(self, from: 0.74, duration: Motion.micro, curve: .enter, key: "songSwitch")
        } else {
            Motion.settle(self)
        }
    }

    func updateBehavior(archive: SongBehaviorArchive?, loadState: SongBehaviorLoadResult) {
        behaviorArchive = archive
        behaviorLoadState = loadState
        updateBehaviorSection()
    }

    @objc private func togglePatterns() {
        if hidesPatternsSection {
            patternsHeadingLabel.isHidden = true
            patternsRow.isHidden = true
            behaviorSection.isHidden = true
            return
        }
        behaviorSection.isHidden = expandsPatternsByDefault ? false : (behaviorDisclosure.state != .on)
        onPatternsHeightChange?(behaviorSection.isHidden ? 0 : behaviorSection.fittingSize.height + headerStack.spacing)
    }

    func setBehaviorMode(_ mode: SongBehaviorHeatmapMode) {
        behaviorMode = mode
        behaviorModeControl.setMode(mode)
        updateBehaviorSection()
    }

    private func showBehaviorHover(_ cell: SongBehaviorHeatmapCell?) {
        guard let cell else {
            behaviorCaptionLabel.stringValue = behaviorLegendText
            behaviorCaptionLabel.toolTip = nil
            return
        }
        let time = FormatSupport.formatDuration(milliseconds: cell.milliseconds)
        let monthLabel = FormatSupport.monthLabel(cell.monthKey)
        let text: String
        if cell.hasData {
            text = "\(monthLabel) · \(cell.plays) plays · \(cell.skips) skips · \(cell.replays) repeats · \(time)"
            behaviorCaptionLabel.textColor = ExplorerTone.secondaryInk
        } else {
            text = "\(monthLabel) · no listening recorded"
            behaviorCaptionLabel.textColor = ExplorerTone.mutedInk
        }
        behaviorCaptionLabel.stringValue = text
        behaviorCaptionLabel.toolTip = nil
    }

    private func setBehaviorPlaceholder(_ text: String) {
        patternsRow.isHidden = true
        patternsHeadingLabel.isHidden = true
        behaviorDisclosure.isHidden = true
        behaviorSection.isHidden = true
        onPatternsHeightChange?(0)
        behaviorHeatmap = nil
        behaviorSummaryText = ""
        behaviorSummaryLabel.stringValue = text
        behaviorSummaryLabel.textColor = ExplorerTone.mutedInk
        behaviorSummaryLabel.toolTip = text
        behaviorModeControl.isHidden = true
        behaviorHeatmapView.update(heatmap: nil, mode: behaviorMode)
        behaviorHeatmapView.isHidden = true
        behaviorHeightConstraint?.constant = 0
        behaviorCaptionLabel.stringValue = ""
        behaviorCaptionLabel.toolTip = nil
        behaviorLegendText = ""
    }

    private func updateBehaviorSection() {
        guard let song else { return }
        guard let archive = behaviorArchive else {
            switch behaviorLoadState {
            case .invalid:
                setBehaviorPlaceholder("Behavior file could not be read · expected song_behavior.json schema version 1")
            case .missing:
                setBehaviorPlaceholder("Behavior data not available · run `just song-behavior` beside songs.json")
            case .loaded:
                setBehaviorPlaceholder("No behavior data for this song in song_behavior.json")
            }
            return
        }
        guard let behavior = archive.song(id: song.id), let summary = behavior.summary, behavior.hasAnyData else {
            let message: String
            if (archive.playActivity?.available ?? false) == false {
                message = "Not covered by behavior data · no play-end or monthly behavior rows for this song"
            } else {
                message = "Not enough behavior data for this song"
            }
            setBehaviorPlaceholder(message)
            return
        }
        if hidesPatternsSection {
            patternsHeadingLabel.isHidden = true
            patternsRow.isHidden = true
            behaviorSection.isHidden = true
        } else if expandsPatternsByDefault {
            patternsRow.isHidden = true
            patternsHeadingLabel.isHidden = false
            behaviorDisclosure.state = .on
            behaviorDisclosure.isHidden = true
        } else {
            patternsRow.isHidden = false
            patternsHeadingLabel.isHidden = true
            behaviorDisclosure.isHidden = false
        }
        var parts: [String] = []
        if let rate = summary.skipRate, summary.resolvedAttempts > 0 {
            parts.append("\(Int((rate * 100).rounded()))% skip rate")
        }
        let repeats = summary.repeatPlays ?? 0
        parts.append("\(repeats) repeat\(repeats == 1 ? "" : "s")")
        if let activity = summary.playActivity {
            if let completion = activity.completionRate {
                parts.append("\(Int((completion * 100).rounded()))% to end")
            }
            if activity.skippedBackwardSegments > 0 {
                parts.append("\(activity.skippedBackwardSegments) skip-back\(activity.skippedBackwardSegments == 1 ? "" : "s")")
            }
        } else if let natural = summary.naturalEndDayRate, (summary.completionEvidenceDays ?? 0) > 0 {
            parts.append("\(Int((natural * 100).rounded()))% natural-end days")
        }
        if summary.confidence == "low" || summary.confidence == "none" {
            parts.append("low sample")
        }
        let summaryText = parts.joined(separator: " · ")
        behaviorSummaryText = summaryText
        behaviorSummaryLabel.stringValue = summaryText
        behaviorSummaryLabel.textColor = InsightPalette.graphite
        let tooltip = [
            "Plays, skips and repeat plays come from Daily Tracks counters (plays + skips = attempts; skip rate = skips / attempts).",
            "Repeat plays = same-day plays beyond the first per song-day.",
            "To-end %, skip-backs and listen share come from matched Play Activity PLAY_END segments, not distinct plays.",
            "\(summary.evidenceGrade) · \(summary.activeDays ?? 0) active days",
            summary.firstDay.map { "First \($0)" } ?? "",
            summary.lastDay.map { "Last \($0)" } ?? ""
        ].filter { !$0.isEmpty }.joined(separator: " ")
        behaviorSummaryLabel.toolTip = tooltip
        behaviorSummaryLabel.setAccessibilityHelp(tooltip)

        let heatmap = SongBehaviorHeatmap(song: behavior, through: archive.through)
        behaviorHeatmap = heatmap
        let hasSkips = (behavior.months ?? []).contains { $0.skips > 0 }
        behaviorModeControl.isHidden = heatmap == nil
        behaviorHeatmapView.isHidden = heatmap == nil
        if let heatmap {
            let rows = heatmap.years.count
            behaviorHeightConstraint?.constant = CGFloat(24 + rows * 33)
            behaviorHeatmapView.update(heatmap: heatmap, mode: behaviorMode)
            behaviorHeatmapView.setAccessibilityLabel(heatmap.accessibilitySummary(mode: behaviorMode))
            let modeName: String
            switch behaviorMode {
            case .plays: modeName = "plays"
            case .skips: modeName = "skips"
            case .replays: modeName = "replays"
            }
            let truncation = heatmap.truncatedYears ? " · showing most recent \(rows) years" : ""
            let skipNote = hasSkips && behaviorMode == .plays ? " · Dot = skips" : ""
            behaviorLegendText = "Monthly \(modeName) · Dim = no data\(skipNote)\(truncation)"
            behaviorCaptionLabel.textColor = ExplorerTone.mutedInk
            behaviorCaptionLabel.stringValue = behaviorLegendText
            behaviorCaptionLabel.toolTip = nil
        } else {
            behaviorHeightConstraint?.constant = 0
            behaviorHeatmapView.update(heatmap: nil, mode: behaviorMode)
            behaviorLegendText = "Not enough monthly data for a heatmap."
            behaviorCaptionLabel.textColor = ExplorerTone.mutedInk
            behaviorCaptionLabel.stringValue = behaviorLegendText
            behaviorCaptionLabel.toolTip = nil
        }
        togglePatterns()
    }

    private var lastTableFitWidth: CGFloat = -1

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
