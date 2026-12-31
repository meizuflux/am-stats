import AppKit


final class SongDetailView: AppSurfaceView {
    let cover = AlbumArtView(cornerStyle: .rounded(radius: Radius.r8))
    var covers: CoverLibrary?
    let titleLabel = NSTextField(labelWithString: "")
    let artistLabel = NSTextField(labelWithString: "")
    let summaryLabel = NSTextField(labelWithString: "")
    let placeholderLabel = NSTextField(wrappingLabelWithString: "Select a song to see its month-by-month plays, skips and time.")
    let singleMonthSummaryLabel = NSTextField(wrappingLabelWithString: "")
    let openHistoryButton = InsightActionButton(title: "View all history", symbolName: "clock.arrow.circlepath", style: .quiet)
    let behaviorDisclosure = NSButton(title: "", target: nil, action: nil)

    let monthlyTableView = SongMonthlyTableView(contentInset: 18, tableInset: 14)

    private(set) var song: SongRecord?
    var showsOpenHistoryAction = true {
        didSet {
            let show = showsOpenHistoryAction && song != nil
            openHistoryButton.isHidden = !show
            openHistoryButton.isEnabled = show
        }
    }
    var onOpenHistory: ((SongRecord) -> Void)?
    var onPatternsHeightChange: ((CGFloat) -> Void)?

    // Clean forwarding accessors for existing explorer and test callers.
    var monthsTitleLabel: NSTextField { monthlyTableView.monthsTitleLabel }
    var monthsEmptyLabel: NSTextField { monthlyTableView.monthsEmptyLabel }
    var monthsTable: NSTableView { monthlyTableView.monthsTable }
    var monthsScroll: NSScrollView { monthlyTableView.monthsScroll }
    var displayedMonths: [SongMonth] { monthlyTableView.displayedMonths }

    private let headerStack = NSStackView()
    private let highlightsRow = NSStackView()
    private let patternsRow = NSStackView()
    let missingMetadataChip = InsightBadgeLabel(
        text: "Missing metadata",
        textColor: Theme.secondaryInk,
        background: Theme.borderSubtle,
        font: Typography.system(10.5, .medium),
        horizontalInset: 8, verticalInset: 3
    )
    let artistUnsureChip = InsightBadgeLabel(
        text: "Artist unsure",
        textColor: Theme.secondaryInk,
        background: Theme.borderSubtle,
        font: Typography.system(10.5, .medium),
        horizontalInset: 8, verticalInset: 3
    )
    let inferredLocalChip = InsightBadgeLabel(
        text: "Includes inferred local",
        textColor: Theme.secondaryInk,
        background: Theme.borderSubtle,
        font: Typography.system(10.5, .medium),
        horizontalInset: 8, verticalInset: 3
    )
    private let peakChip = InsightBadgeLabel(
        text: "",
        textColor: Theme.raspberryDeep,
        background: Theme.raspberryTint,
        font: Typography.system(10.5, .semibold),
        horizontalInset: 8, verticalInset: 3
    )
    private let firstHeardChip = InsightBadgeLabel(
        text: "",
        textColor: Theme.secondaryInk,
        background: Theme.borderSubtle,
        font: Typography.system(10.5, .medium),
        horizontalInset: 8, verticalInset: 3
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Border-light tonal inset (no nested outer box border).
        cornerRadius = Radius.r14
        fillColor = Theme.surfaceSubtle
        borderColor = .clear
        borderWidth = 0
        shadowOpacity = 0

        titleLabel.font = Typography.system(19, .bold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.usesSingleLineMode = false
        titleLabel.cell?.wraps = true
        titleLabel.cell?.isScrollable = false
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        artistLabel.font = Typography.system(13, .medium)
        artistLabel.textColor = Theme.secondaryInk
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        singleMonthSummaryLabel.font = Typography.system(12, .regular)
        singleMonthSummaryLabel.textColor = Theme.textTertiary
        singleMonthSummaryLabel.maximumNumberOfLines = 2
        singleMonthSummaryLabel.lineBreakMode = .byWordWrapping
        singleMonthSummaryLabel.isHidden = true
        singleMonthSummaryLabel.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = Typography.digits(12, .semibold)
        summaryLabel.textColor = Theme.raspberryDeep
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        highlightsRow.orientation = .horizontal
        highlightsRow.alignment = .centerY
        highlightsRow.spacing = 6
        highlightsRow.detachesHiddenViews = true
        highlightsRow.addArrangedSubview(missingMetadataChip)
        highlightsRow.addArrangedSubview(artistUnsureChip)
        highlightsRow.addArrangedSubview(inferredLocalChip)
        highlightsRow.addArrangedSubview(peakChip)
        highlightsRow.addArrangedSubview(firstHeardChip)
        missingMetadataChip.isHidden = true
        artistUnsureChip.isHidden = true
        inferredLocalChip.isHidden = true

        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        cover.setAccessibilityElement(false)
        let identity = NSStackView(views: [titleLabel, artistLabel])
        identity.orientation = .vertical
        identity.alignment = .leading
        identity.spacing = 3
        let heading = NSStackView(views: [cover, identity])
        heading.alignment = .centerY
        heading.spacing = 14
        NSLayoutConstraint.activate([
            cover.widthAnchor.constraint(equalToConstant: 46),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            titleLabel.widthAnchor.constraint(equalTo: identity.widthAnchor),
            artistLabel.widthAnchor.constraint(lessThanOrEqualTo: identity.widthAnchor)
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
        patternsLabel.font = Typography.system(12, .medium)
        patternsLabel.setAccessibilityElement(false)
        patternsRow.spacing = 4
        patternsRow.addArrangedSubview(behaviorDisclosure)
        patternsRow.addArrangedSubview(patternsLabel)
        headerStack.addArrangedSubview(patternsRow)

        placeholderLabel.font = Typography.system(12.5, .regular)
        placeholderLabel.textColor = Theme.secondaryInk
        placeholderLabel.alignment = .center
        placeholderLabel.maximumNumberOfLines = 0
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

        for view in [headerStack, singleMonthSummaryLabel, monthlyTableView, placeholderLabel] as [NSView] {
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            headerStack.topAnchor.constraint(equalTo: topAnchor, constant: 16),

            singleMonthSummaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            singleMonthSummaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            singleMonthSummaryLabel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 10),
            singleMonthSummaryLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),

            monthlyTableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            monthlyTableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            monthlyTableView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 12),
            monthlyTableView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),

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

    override func refreshAppearance() {
        super.refreshAppearance()
        monthlyTableView.refreshAppearance()
    }

    func update(song: SongRecord?) {
        let changed = self.song?.id != song?.id
        self.song = song
        if changed {
            cover.display(
                using: covers,
                id: song?.id,
                title: song?.title,
                artist: song?.displayArtist,
                album: song?.displayAlbumTitle,
                preferAlbumArtist: song?.prefersAlbumArtistArtwork ?? false,
                allowTitleOnlyFallback: song?.allowsTitleOnlyArtworkFallback ?? true
            )
        }
        guard let song else {
            placeholderLabel.isHidden = false
            headerStack.isHidden = true
            openHistoryButton.isHidden = true
            openHistoryButton.isEnabled = false
            openHistoryButton.setAccessibilityLabel("View all history for selected song")
            patternsRow.isHidden = true
            behaviorDisclosure.isHidden = true
            singleMonthSummaryLabel.isHidden = true
            onPatternsHeightChange?(0)
            monthlyTableView.update(song: nil)
            setAccessibilityLabel("Song detail. No song selected.")
            return
        }

        let peakEntry = song.months.max { lhs, rhs in
            if lhs.plays != rhs.plays { return lhs.plays < rhs.plays }
            if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds < rhs.milliseconds }
            return lhs.month < rhs.month
        }

        placeholderLabel.isHidden = true
        headerStack.isHidden = false
        openHistoryButton.isHidden = !showsOpenHistoryAction
        openHistoryButton.isEnabled = showsOpenHistoryAction
        openHistoryButton.setAccessibilityLabel(showsOpenHistoryAction ? "View all history for \(song.title)" : "View all history for selected song")
        titleLabel.stringValue = song.title
        titleLabel.toolTip = song.title
        let artistBase = song.displayArtist ?? (song.hasUnsureArtist ? "Artist unsure" : "Artist not listed")
        if song.isActivityOnly,
           let album = song.displayAlbumTitle {
            artistLabel.stringValue = "\(artistBase) · \(album)"
        } else {
            artistLabel.stringValue = artistBase
        }
        artistLabel.textColor = song.displayArtist == nil ? Theme.mutedInk : Theme.secondaryInk
        artistLabel.isHidden = false

        let duration = FormatSupport.formatDuration(milliseconds: song.totalMilliseconds)
        let monthCount = song.monthsNewestFirst.count
        let monthsWord = monthCount == 1 ? "month" : "months"
        if song.hasUnknownPlayCounts {
            summaryLabel.stringValue = "\(duration) · Plays unavailable · Skips unavailable · \(monthCount) \(monthsWord)"
        } else {
            summaryLabel.stringValue = "\(song.totalPlays) \(song.totalPlays == 1 ? "play" : "plays") · \(song.totalSkips) \(song.totalSkips == 1 ? "skip" : "skips") · \(duration) · \(monthCount) \(monthsWord)"
        }

        missingMetadataChip.isHidden = !song.isActivityOnly
        missingMetadataChip.toolTip = "Reported from listening history without a matched release. Play and skip counts are unavailable."
        artistUnsureChip.isHidden = !song.hasUnsureArtist
        artistUnsureChip.toolTip = "Conflicting artist evidence prevented automatic artist matching. No artist name or cover has been assigned."
        inferredLocalChip.isHidden = !song.hasInferredLocalListening
        inferredLocalChip.text = song.hasUnknownPlayCounts ? "Inferred local music" : "Includes inferred local"
        inferredLocalChip.toolTip = song.inferredLocalExplanation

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

        let showMonthTable = monthlyTableView.update(song: song, peakEntry: peakEntry)
        let hasStatusChips = !missingMetadataChip.isHidden || !artistUnsureChip.isHidden || !inferredLocalChip.isHidden
        highlightsRow.isHidden = !(hasStatusChips || (showMonthTable && (!peakChip.isHidden || !firstHeardChip.isHidden)))

        if !showMonthTable && !monthlyTableView.displayedMonths.isEmpty {
            let monthName = SongsPresentation.monthTitle(monthlyTableView.displayedMonths[0].month)
            if song.hasUnknownPlayCounts {
                singleMonthSummaryLabel.stringValue = "First seen \(monthName) · \(duration) · Plays unavailable"
            } else {
                let playsText = "\(song.totalPlays) \(song.totalPlays == 1 ? "play" : "plays")"
                singleMonthSummaryLabel.stringValue = "First seen \(monthName) · Peak \(monthName) · \(playsText)"
            }
            singleMonthSummaryLabel.isHidden = false
        } else {
            singleMonthSummaryLabel.isHidden = true
        }

        var statusNotes: [String] = []
        if song.isActivityOnly { statusNotes.append("missing metadata") }
        if song.hasUnsureArtist { statusNotes.append("artist unsure") }
        if song.hasInferredLocalListening {
            statusNotes.append(song.hasUnknownPlayCounts ? "inferred local music" : "includes inferred local listening")
        }
        let statusSuffix = statusNotes.isEmpty ? "" : " (\(statusNotes.joined(separator: ", ")))"
        let artistA11y = song.hasUnsureArtist ? "artist unsure" : "by \(artistBase)"
        setAccessibilityLabel("Song detail for \(song.title), \(artistA11y)\(statusSuffix): \(summaryLabel.stringValue).")

        if changed, window?.isVisible == true, !Motion.systemReduceMotion {
            Motion.pulse(self, from: 0.74, duration: Motion.micro, curve: .enter, key: "songSwitch")
        } else {
            Motion.settle(self)
        }
    }

    @objc private func togglePatterns() {
        onPatternsHeightChange?(0)
    }

}
