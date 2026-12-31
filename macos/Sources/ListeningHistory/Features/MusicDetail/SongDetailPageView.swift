import AppKit

final class SongDetailPageView: NSView {
    let topBar = NSView()
    let backButton = HomeLinkButton(title: "Back", target: nil, action: nil)
    let closeButton = HomeLinkButton(title: "", target: nil, action: nil)

    let scopeBar = NSView()
    let scopeLabel = NSTextField(labelWithString: "")
    let exploreButton = HomeLinkButton(title: "Explore more", target: nil, action: nil)

    let columnsView = SongPageColumnsView()
    let mainStack = NSStackView()
    let inspectorStack = NSStackView()

    let recordContentView = NSStackView()
    let cover = AlbumArtView(cornerStyle: .rounded(radius: 8))
    let titleLabel = NSTextField(labelWithString: "")
    let artistButton = MusicLinkButton(
        title: "",
        identifier: "music-detail-artist-link",
        color: Theme.raspberryDeep,
        fontSize: 14,
        weight: .medium
    )
    let artistLabel = NSTextField(labelWithString: "")
    let summaryLabel = NSTextField(labelWithString: "")
    let singleMonthSummaryLabel = NSTextField(wrappingLabelWithString: "")
    let patternsHeadingLabel = NSTextField(labelWithString: "Listening patterns")
    let monthlyTableView = SongMonthlyTableView(contentInset: 0, tableInset: -4, prefersChart: true)

    // Day-only hero header (songs observed in listening.duckdb day detail without a songs record).
    let dayOnlyHero = NSView()
    let dayOnlyCover = AlbumArtView(cornerStyle: .rounded(radius: 8))
    let dayOnlyTitle = NSTextField(wrappingLabelWithString: "")
    let dayOnlyArtistButton = MusicLinkButton(
        title: "",
        identifier: "music-detail-artist-link",
        color: Theme.raspberryDeep,
        fontSize: 14,
        weight: .medium
    )
    let dayOnlyArtistLabel = NSTextField(labelWithString: "")
    let dayOnlyStats = NSTextField(labelWithString: "")

    let notesLabel = NSTextField(wrappingLabelWithString: "")
    let coverageLabel = NSTextField(wrappingLabelWithString: "")
    let openSongsButton = MusicLinkButton(
        title: "View in Songs",
        accessibilityLabel: "View in Songs",
        toolTip: nil,
        identifier: "music-detail-open-songs-song",
        color: Theme.raspberryDeep,
        fontSize: 12.5,
        weight: .semibold,
        alignment: .center
    )

    private(set) var song: SongRecord?
    private(set) var calendarView: SongListeningCalendar?
    private(set) var navigationButtons: [MusicLinkButton] = []
    private(set) var actionButtons: [MusicLinkButton] = []

    var onBack: (() -> Void)?
    var onClose: (() -> Void)?
    var onNavigate: ((MusicRoute) -> Void)?
    var onOpenSongs: ((MusicSongsAction) -> Void)?
    var onExploreMore: (() -> Void)?

    var isSidebarMode = false {
        didSet {
            guard oldValue != isSidebarMode else { return }
            applyLayoutMode()
        }
    }
    var canPop = false

    private var columnsTopToTopBar: NSLayoutConstraint?
    private var columnsTopToScopeBar: NSLayoutConstraint?
    private var recordCoverSizeConstraint: NSLayoutConstraint?
    private var dayOnlyCoverSizeConstraint: NSLayoutConstraint?
    private var monthsHeightConstraint: NSLayoutConstraint?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        buildLayout()
        applyLayoutMode()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var displayedTitle: String {
        if !recordContentView.isHidden {
            return titleLabel.stringValue
        }
        return dayOnlyTitle.stringValue
    }


    private func buildLayout() {
        backButton.isBordered = false
        backButton.font = FontSupport.system(size: 12.5, weight: .medium)
        backButton.contentTintColor = Theme.raspberryDeep
        backButton.imagePosition = .imageLeading
        backButton.imageHugsTitle = true
        backButton.focusRingType = .exterior
        if let chevron = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold)) {
            chevron.isTemplate = true
            backButton.image = chevron
        }
        backButton.target = self
        backButton.action = #selector(backPressed)
        backButton.identifier = NSUserInterfaceItemIdentifier("music-detail-back-song")
        backButton.setAccessibilityLabel("Back")
        backButton.translatesAutoresizingMaskIntoConstraints = false

        MusicDetailUI.configureCloseButton(
            closeButton,
            identifier: "music-detail-close-song",
            target: self,
            action: #selector(closePressed)
        )

        let leadingActions = NSStackView(views: [backButton])
        leadingActions.orientation = .horizontal
        leadingActions.alignment = .centerY
        leadingActions.spacing = 12
        leadingActions.detachesHiddenViews = true
        leadingActions.translatesAutoresizingMaskIntoConstraints = false

        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(leadingActions)
        topBar.addSubview(closeButton)
        NSLayoutConstraint.activate([
            topBar.heightAnchor.constraint(equalToConstant: 24),
            leadingActions.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            leadingActions.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            leadingActions.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),
            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
        ])

        MusicDetailUI.buildScopeBar(
            scopeBar,
            label: scopeLabel,
            button: exploreButton,
            identifier: "music-detail-explore-more-song",
            target: self,
            action: #selector(exploreMorePressed)
        )

        buildRecordContentView()
        buildDayOnlyHero()

        notesLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        notesLabel.textColor = Theme.textTertiary
        notesLabel.maximumNumberOfLines = 0
        notesLabel.lineBreakMode = .byWordWrapping
        notesLabel.isHidden = true
        notesLabel.translatesAutoresizingMaskIntoConstraints = false

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        MusicDetailUI.appendFullWidth(recordContentView, to: mainStack)
        MusicDetailUI.appendFullWidth(dayOnlyHero, to: mainStack)
        MusicDetailUI.appendFullWidth(notesLabel, to: mainStack)

        inspectorStack.orientation = .vertical
        inspectorStack.alignment = .leading
        inspectorStack.spacing = 18
        inspectorStack.translatesAutoresizingMaskIntoConstraints = false

        coverageLabel.font = FontSupport.system(size: 11, weight: .regular)
        coverageLabel.textColor = Theme.textTertiary
        coverageLabel.maximumNumberOfLines = 0
        coverageLabel.lineBreakMode = .byWordWrapping
        coverageLabel.translatesAutoresizingMaskIntoConstraints = false

        openSongsButton.wantsLayer = true
        openSongsButton.layer?.cornerRadius = 8
        openSongsButton.layer?.cornerCurve = .continuous
        openSongsButton.layer?.borderWidth = 0.75
        openSongsButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        updateOpenSongsAppearance()

        columnsView.configure(main: mainStack, inspector: inspectorStack)
        columnsView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(topBar)
        addSubview(scopeBar)
        addSubview(columnsView)
        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor),

            scopeBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            scopeBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            scopeBar.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6),

            columnsView.leadingAnchor.constraint(equalTo: leadingAnchor),
            columnsView.trailingAnchor.constraint(equalTo: trailingAnchor),
            columnsView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        // A hidden scope bar must not leave a blank strip: the content hangs off
        // whichever of the two bars is actually showing.
        let toTopBar = columnsView.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 8)
        let toScopeBar = columnsView.topAnchor.constraint(equalTo: scopeBar.bottomAnchor, constant: 14)
        columnsTopToTopBar = toTopBar
        columnsTopToScopeBar = toScopeBar
        toTopBar.isActive = true
    }

    private func buildRecordContentView() {
        recordContentView.orientation = .vertical
        recordContentView.alignment = .leading
        recordContentView.spacing = 10
        recordContentView.translatesAutoresizingMaskIntoConstraints = false
        recordContentView.isHidden = true

        cover.setAccessibilityElement(false)
        cover.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = FontSupport.system(size: 24, weight: .bold)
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

        artistButton.isHidden = true

        let identity = NSStackView(views: [titleLabel, artistLabel, artistButton])
        identity.orientation = .vertical
        identity.alignment = .leading
        identity.spacing = 3

        let heading = NSStackView(views: [cover, identity])
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.spacing = 14
        let coverSize = cover.widthAnchor.constraint(equalToConstant: 88)
        recordCoverSizeConstraint = coverSize
        NSLayoutConstraint.activate([
            coverSize,
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            titleLabel.widthAnchor.constraint(equalTo: identity.widthAnchor),
            artistLabel.widthAnchor.constraint(lessThanOrEqualTo: identity.widthAnchor),
            artistButton.widthAnchor.constraint(lessThanOrEqualTo: identity.widthAnchor)
        ])

        summaryLabel.font = FontSupport.monospacedDigit(size: 13, weight: .medium)
        summaryLabel.textColor = Theme.textSecondary
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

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


        let monthsHeight = monthlyTableView.monthsScroll.heightAnchor.constraint(equalToConstant: 0)
        monthsHeightConstraint = monthsHeight
        monthsHeight.isActive = true
        monthlyTableView.onModeChange = { [weak self] _ in
            guard let self, let song = self.song else { return }
            self.updateMonthsHeight(for: song)
            self.needsLayout = true
        }

        MusicDetailUI.appendFullWidth(heading, to: recordContentView)
        recordContentView.setCustomSpacing(4, after: heading)
        recordContentView.addArrangedSubview(summaryLabel)
        summaryLabel.widthAnchor.constraint(lessThanOrEqualTo: recordContentView.widthAnchor).isActive = true
        recordContentView.setCustomSpacing(10, after: summaryLabel)
        MusicDetailUI.appendFullWidth(patternsHeadingLabel, to: recordContentView)
        recordContentView.setCustomSpacing(6, after: patternsHeadingLabel)
        MusicDetailUI.appendFullWidth(singleMonthSummaryLabel, to: recordContentView)
        MusicDetailUI.appendFullWidth(monthlyTableView, to: recordContentView)
    }

    private func buildDayOnlyHero() {
        dayOnlyHero.translatesAutoresizingMaskIntoConstraints = false
        dayOnlyHero.isHidden = true
        dayOnlyCover.translatesAutoresizingMaskIntoConstraints = false
        dayOnlyCover.setAccessibilityElement(true)

        dayOnlyTitle.font = FontSupport.system(size: 24, weight: .bold)
        dayOnlyTitle.textColor = Theme.textPrimary
        dayOnlyTitle.maximumNumberOfLines = 3
        dayOnlyTitle.lineBreakMode = .byWordWrapping
        dayOnlyTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dayOnlyTitle.translatesAutoresizingMaskIntoConstraints = false

        dayOnlyArtistButton.isHidden = true

        dayOnlyArtistLabel.font = FontSupport.system(size: 14, weight: .medium)
        dayOnlyArtistLabel.textColor = Theme.textSecondary
        dayOnlyArtistLabel.lineBreakMode = .byTruncatingTail
        dayOnlyArtistLabel.translatesAutoresizingMaskIntoConstraints = false

        dayOnlyStats.font = FontSupport.monospacedDigit(size: 13, weight: .medium)
        dayOnlyStats.textColor = Theme.textSecondary
        dayOnlyStats.lineBreakMode = .byTruncatingTail
        dayOnlyStats.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [dayOnlyTitle, dayOnlyArtistButton, dayOnlyArtistLabel, dayOnlyStats])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false
        dayOnlyHero.addSubview(dayOnlyCover)
        dayOnlyHero.addSubview(textStack)
        let coverSize = dayOnlyCover.widthAnchor.constraint(equalToConstant: 88)
        dayOnlyCoverSizeConstraint = coverSize
        NSLayoutConstraint.activate([
            dayOnlyCover.leadingAnchor.constraint(equalTo: dayOnlyHero.leadingAnchor),
            dayOnlyCover.topAnchor.constraint(equalTo: dayOnlyHero.topAnchor),
            coverSize,
            dayOnlyCover.heightAnchor.constraint(equalTo: dayOnlyCover.widthAnchor),
            dayOnlyHero.heightAnchor.constraint(greaterThanOrEqualTo: dayOnlyCover.heightAnchor),

            textStack.leadingAnchor.constraint(equalTo: dayOnlyCover.trailingAnchor, constant: 16),
            textStack.trailingAnchor.constraint(equalTo: dayOnlyHero.trailingAnchor),
            textStack.centerYAnchor.constraint(equalTo: dayOnlyCover.centerYAnchor),
            dayOnlyTitle.widthAnchor.constraint(equalTo: textStack.widthAnchor)
        ])
    }


    func reset() {
        for view in inspectorStack.arrangedSubviews {
            inspectorStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        calendarView = nil
        navigationButtons.removeAll()
        actionButtons.removeAll()
        song = nil
        recordContentView.isHidden = true
        dayOnlyHero.isHidden = true
        artistButton.isHidden = true
        artistButton.route = nil
        artistButton.onClick = nil
        dayOnlyArtistButton.isHidden = true
        dayOnlyArtistButton.route = nil
        dayOnlyArtistButton.onClick = nil
        patternsHeadingLabel.isHidden = true
        singleMonthSummaryLabel.isHidden = true
        monthlyTableView.update(song: nil)
        monthlyTableView.isHidden = true
        monthsHeightConstraint?.constant = 0
        notesLabel.stringValue = ""
        notesLabel.isHidden = true
        openSongsButton.onClick = nil
    }

    func updateScopeBar(activeScope: MusicDetailScope) {
        let showBar = !activeScope.isAllTime
        scopeBar.isHidden = !showBar
        if showBar {
            columnsTopToTopBar?.isActive = false
            columnsTopToScopeBar?.isActive = true
        } else {
            columnsTopToScopeBar?.isActive = false
            columnsTopToTopBar?.isActive = true
        }
        exploreButton.isHidden = true
        if showBar {
            scopeLabel.stringValue = "Showing \(activeScope.label)"
        }
    }

    func render(
        page: MusicSongPage,
        activeScope: MusicDetailScope,
        canGoBack: Bool,
        covers: CoverLibrary?,
        coverageText: String,
        coverageHelp: String?,
    ) {
        reset()
        updateScopeBar(activeScope: activeScope)
        backButton.isHidden = isSidebarMode ? !canPop : !canGoBack

        // Wire the visible "View in Songs" button directly — no hidden proxy button.
        let songsAction = MusicSongsAction(songID: page.record?.id, query: page.title)
        let songsA11y = page.record.map { "Open \($0.title) in Songs" } ?? "Open Songs to search for \(page.title)"
        openSongsButton.configure(title: "View in Songs", accessibilityLabel: songsA11y, toolTip: nil)
        openSongsButton.onClick = { [weak self] in
            self?.onOpenSongs?(songsAction)
        }
        actionButtons.append(openSongsButton)

        let observed = page.daysStatus == .available ? page.observed : nil

        if let record = page.record {
            song = record
            dayOnlyHero.isHidden = true
            recordContentView.isHidden = false

            let singleObservedAlbum = page.observed?.albums.count == 1 ? page.observed?.albums[0].title : nil
            let coverAlbum = record.displayAlbumTitle ?? MusicIdentity.display(singleObservedAlbum)
            cover.display(
                using: covers,
                id: record.id,
                title: record.title,
                artist: record.displayArtist,
                album: coverAlbum,
                preferAlbumArtist: record.isActivityOnly && coverAlbum != nil && record.displayArtist != nil,
                allowTitleOnlyFallback: record.allowsTitleOnlyArtworkFallback
            )
            titleLabel.stringValue = record.title
            titleLabel.toolTip = record.title

            let artist = record.displayArtist ?? (record.hasUnsureArtist ? "Artist unsure" : "Artist not listed")
            if let artistRoute = page.artistRoute, let creditedArtist = page.artist, record.displayArtist != nil {
                artistButton.configure(
                    title: creditedArtist,
                    accessibilityLabel: "View artist \(creditedArtist)",
                    toolTip: nil
                )
                artistButton.route = artistRoute
                artistButton.onClick = { [weak self] in
                    self?.onNavigate?(artistRoute)
                }
                artistButton.isHidden = false
                artistLabel.isHidden = true
                navigationButtons.append(artistButton)
            } else {
                artistButton.isHidden = true
                artistLabel.stringValue = artist
                artistLabel.textColor = record.displayArtist == nil ? Theme.mutedInk : Theme.secondaryInk
                artistLabel.isHidden = false
            }

            let duration = FormatSupport.formatDuration(milliseconds: record.totalMilliseconds)
            if record.hasUnknownPlayCounts {
                summaryLabel.stringValue = "\(duration) · Plays unavailable · Skips unavailable"
            } else {
                summaryLabel.stringValue = "\(record.totalPlays) \(record.totalPlays == 1 ? "play" : "plays") · \(duration) · \(record.totalSkips) \(record.totalSkips == 1 ? "skip" : "skips")"
            }

            let showMonthTable = monthlyTableView.update(song: record)
            monthlyTableView.isHidden = !showMonthTable && !monthlyTableView.displayedMonths.isEmpty
            updateMonthsHeight(for: record)

            if activeScope.isAllTime && !showMonthTable && !monthlyTableView.displayedMonths.isEmpty {
                let monthName = SongsPresentation.monthTitle(monthlyTableView.displayedMonths[0].month)
                if record.hasUnknownPlayCounts {
                    singleMonthSummaryLabel.stringValue = "First seen \(monthName) · \(duration) · Plays unavailable"
                } else {
                    let playsText = "\(record.totalPlays) \(record.totalPlays == 1 ? "play" : "plays")"
                    singleMonthSummaryLabel.stringValue = "First seen \(monthName) · Peak \(monthName) · \(playsText)"
                }
                singleMonthSummaryLabel.isHidden = false
            } else {
                singleMonthSummaryLabel.isHidden = true
            }

            var detailNotes: [String] = []
            if page.notes.contains(where: { $0.hasPrefix("Song ID ") }) {
                detailNotes.append("The original song ID was unavailable. Matched by song details.")
            }
            if record.hasUnsureArtist {
                detailNotes.append("Conflicting artist evidence prevented automatic artist matching. No artist name or cover has been assigned.")
            }
            if !detailNotes.isEmpty {
                notesLabel.stringValue = detailNotes.joined(separator: "\n")
                notesLabel.isHidden = false
            }

            let artistA11y = record.hasUnsureArtist ? "artist unsure" : "by \(artist)"
            recordContentView.setAccessibilityLabel("Song detail for \(record.title), \(artistA11y): \(summaryLabel.stringValue).")
        } else {
            recordContentView.isHidden = true
            dayOnlyHero.isHidden = false
            dayOnlyTitle.stringValue = page.title
            let artistText = page.artist ?? "Artist not listed"
            if let artistRoute = page.artistRoute, let artist = page.artist {
                dayOnlyArtistButton.configure(
                    title: artist,
                    accessibilityLabel: "View artist \(artist)",
                    toolTip: nil
                )
                dayOnlyArtistButton.route = artistRoute
                dayOnlyArtistButton.onClick = { [weak self] in
                    self?.onNavigate?(artistRoute)
                }
                dayOnlyArtistButton.isHidden = false
                dayOnlyArtistLabel.isHidden = true
                navigationButtons.append(dayOnlyArtistButton)
            } else {
                dayOnlyArtistButton.isHidden = true
                dayOnlyArtistLabel.stringValue = artistText
                dayOnlyArtistLabel.isHidden = false
            }
            let singleObservedAlbum = page.observed?.albums.count == 1 ? MusicIdentity.display(page.observed?.albums[0].title) : nil
            let dayArtist = MusicIdentity.display(page.artist)
            dayOnlyCover.display(
                using: covers,
                title: page.title,
                artist: dayArtist,
                album: singleObservedAlbum,
                preferAlbumArtist: singleObservedAlbum != nil && dayArtist != nil,
                allowTitleOnlyFallback: dayArtist != nil
            )
            dayOnlyCover.accessibilityText = "Song artwork or representative cover for \(page.title) · \(artistText)"

            var statParts: [String] = []
            if let observed {
                if observed.plays.state != .unavailable {
                    statParts.append(MusicDetailUI.counterText(observed.plays, noun: "play"))
                }
                statParts.append(FormatSupport.formatDuration(milliseconds: observed.observedMilliseconds))
                if observed.skips.state != .unavailable {
                    statParts.append(MusicDetailUI.counterText(observed.skips, noun: "skip"))
                }
            }
            if activeScope.isAllTime {
                statParts.append("Observed in day detail only")
            } else if observed == nil {
                statParts.append("No listening in \(activeScope.label)")
            }
            dayOnlyStats.stringValue = statParts.joined(separator: " · ")

            let uniqueNotes = page.notes.filter { !$0.isEmpty }
            if !uniqueNotes.isEmpty {
                notesLabel.stringValue = uniqueNotes.joined(separator: "\n")
                notesLabel.isHidden = false
            }
        }

        if let observed, !observed.dailyTime.isEmpty {
            let calendar = SongListeningCalendar(
                dailyTime: observed.dailyTime,
                alwaysExpanded: true,
                hidesSingleMonthHeader: !activeScope.isAllTime
            )
            calendarView = calendar
            MusicDetailUI.appendFullWidth(calendar, to: inspectorStack)
        }

        if let observed, !observed.albums.isEmpty {
            if !inspectorStack.arrangedSubviews.isEmpty {
                MusicDetailUI.appendFullWidth(HairlineView(axis: .horizontal, color: Theme.hairline), to: inspectorStack)
            }
            let heading = NSTextField(labelWithString: "Appears on")
            heading.font = FontSupport.system(size: 14.5, weight: .semibold)
            heading.textColor = Theme.textPrimary
            MusicDetailUI.appendFullWidth(heading, to: inspectorStack)
            inspectorStack.setCustomSpacing(8, after: heading)

            for (idx, album) in observed.albums.enumerated() {
                let button = makeNavigationButton(
                    title: album.title,
                    accessibilityLabel: "Album \(album.title) by \(album.artist ?? "artist not credited")",
                    route: album.route,
                    identifier: "music-detail-observed-album-\(album.title)"
                )
                let meta = MusicDetailUI.metaLabel("\(album.artist ?? "Artist not credited") · \(FormatSupport.formatDuration(milliseconds: album.observedMilliseconds)) · \(album.observedDayCount) \(album.observedDayCount == 1 ? "day" : "days")")
                let row = MusicDetailUI.linkRow(button: button, meta: meta)
                MusicDetailUI.appendFullWidth(row, to: inspectorStack)
                if idx + 1 < observed.albums.count {
                    MusicDetailUI.appendFullWidth(HairlineView(axis: .horizontal, color: Theme.hairline.withAlphaComponent(0.6)), to: inspectorStack)
                }
            }
            if observed.rowsWithMissingAlbum > 0 {
                MusicDetailUI.appendFullWidth(MusicDetailUI.stateLabel("Some listening history has no album credit."), to: inspectorStack)
            }
        }

        // Coverage footer only on All Time (scoped sidebar already shows "Showing <period>" once at top).
        if activeScope.isAllTime && !coverageText.isEmpty {
            if !inspectorStack.arrangedSubviews.isEmpty {
                MusicDetailUI.appendFullWidth(HairlineView(axis: .horizontal, color: Theme.hairline), to: inspectorStack)
            }
            coverageLabel.stringValue = coverageText
            coverageLabel.setAccessibilityHelp(coverageHelp)
            MusicDetailUI.appendFullWidth(coverageLabel, to: inspectorStack)
        }

        if !inspectorStack.arrangedSubviews.isEmpty {
            inspectorStack.setCustomSpacing(16, after: inspectorStack.arrangedSubviews[inspectorStack.arrangedSubviews.count - 1])
        }
        MusicDetailUI.appendFullWidth(openSongsButton, to: inspectorStack)

        setAccessibilityLabel("Song detail for \(page.title) by \(page.artist ?? "artist not listed")")
    }

    func renderOptimisticPreview(
        id: String?,
        title: String?,
        artist: String?,
        scope: MusicDetailScope,
        canGoBack: Bool,
        covers: CoverLibrary?
    ) {
        reset()
        updateScopeBar(activeScope: scope)
        backButton.isHidden = isSidebarMode ? !canPop : !canGoBack

        recordContentView.isHidden = true
        dayOnlyHero.isHidden = false
        let displayTitle = title ?? "Song"
        let displayArtist = artist ?? ""
        dayOnlyTitle.stringValue = displayTitle
        dayOnlyArtistButton.isHidden = true
        dayOnlyArtistLabel.stringValue = displayArtist
        dayOnlyArtistLabel.isHidden = displayArtist.isEmpty
        dayOnlyStats.stringValue = "Loading details…"
        dayOnlyCover.display(using: covers, id: id, title: title, artist: artist)

        let previewAction = MusicSongsAction(songID: id, query: title)
        openSongsButton.configure(title: "View in Songs", accessibilityLabel: "View in Songs", toolTip: nil)
        openSongsButton.onClick = { [weak self] in
            self?.onOpenSongs?(previewAction)
        }
        actionButtons.append(openSongsButton)
        MusicDetailUI.appendFullWidth(openSongsButton, to: inspectorStack)
    }

    func refreshAppearance() {
        monthlyTableView.refreshAppearance()
        updateOpenSongsAppearance()
        MusicDetailUI.refreshBentoAppearance(in: self)
    }


    private func makeNavigationButton(
        title: String,
        accessibilityLabel: String,
        route: MusicRoute,
        identifier: String
    ) -> MusicLinkButton {
        let button = MusicLinkButton(
            title: title,
            accessibilityLabel: accessibilityLabel,
            toolTip: nil,
            identifier: identifier
        )
        button.route = route
        button.onClick = { [weak self] in
            self?.onNavigate?(route)
        }
        navigationButtons.append(button)
        return button
    }

    private func updateMonthsHeight(for record: SongRecord) {
        let rows = record.months.count
        guard rows >= 2, !monthlyTableView.showsChart else {
            monthsHeightConstraint?.constant = 0
            return
        }
        let table = monthlyTableView.monthsTable
        let spacing = table.intercellSpacing.height
        monthsHeightConstraint?.constant = CGFloat(rows) * (table.rowHeight + spacing) + 4
    }

    private func updateOpenSongsAppearance() {
        openSongsButton.setLayerBackground(Theme.raspberryTint)
        openSongsButton.setLayerBorder(Theme.raspberryBorder)
    }

    private func applyLayoutMode() {
        closeButton.isHidden = !isSidebarMode
        columnsView.forceStacked = isSidebarMode
        recordCoverSizeConstraint?.constant = isSidebarMode ? 72 : 88
        titleLabel.font = FontSupport.system(size: isSidebarMode ? 20 : 24, weight: .bold)
        dayOnlyCoverSizeConstraint?.constant = isSidebarMode ? 72 : 88
        dayOnlyTitle.font = FontSupport.system(size: isSidebarMode ? 20 : 24, weight: .bold)
    }

    @objc private func backPressed() {
        onBack?()
    }

    @objc private func closePressed() {
        onClose?()
    }

    @objc private func exploreMorePressed() {
        onExploreMore?()
    }
}

final class SongPageColumnsView: NSView {
    private var mainView: NSView?
    private var inspectorView: NSView?
    private let stackDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
    private var wideConstraints: [NSLayoutConstraint] = []
    private var stackedConstraints: [NSLayoutConstraint] = []
    private var isStacked = false
    var forceStacked = false {
        didSet {
            guard oldValue != forceStacked else { return }
            updateStacking(forWidth: bounds.width)
        }
    }
    static let stackThreshold: CGFloat = 860
    static let inspectorWidth: CGFloat = 292
    static let columnGutter: CGFloat = 32

    func configure(main: NSView, inspector: NSView) {
        self.mainView = main
        self.inspectorView = inspector
        stackDivider.isHidden = true
        addSubview(main)
        addSubview(stackDivider)
        addSubview(inspector)

        let wideMainHug = main.bottomAnchor.constraint(equalTo: bottomAnchor)
        wideMainHug.priority = .init(249)
        let wideInspectorHug = inspector.bottomAnchor.constraint(equalTo: bottomAnchor)
        wideInspectorHug.priority = .init(248)

        wideConstraints = [
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
            main.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            wideMainHug,

            inspector.leadingAnchor.constraint(equalTo: main.trailingAnchor, constant: Self.columnGutter),
            inspector.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspector.topAnchor.constraint(equalTo: topAnchor),
            inspector.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            wideInspectorHug,
            inspector.widthAnchor.constraint(equalToConstant: Self.inspectorWidth)
        ]

        stackedConstraints = [
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.trailingAnchor.constraint(equalTo: trailingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),

            stackDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackDivider.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 20),

            inspector.leadingAnchor.constraint(equalTo: leadingAnchor),
            inspector.trailingAnchor.constraint(equalTo: trailingAnchor),
            inspector.topAnchor.constraint(equalTo: stackDivider.bottomAnchor, constant: 18),
            inspector.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]

        isStacked = forceStacked
        stackDivider.isHidden = !isStacked
        NSLayoutConstraint.activate(isStacked ? stackedConstraints : wideConstraints)
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        updateStacking(forWidth: bounds.width)
    }

    private func updateStacking(forWidth width: CGFloat) {
        let shouldStack = forceStacked || (width > 0 && width < Self.stackThreshold)
        guard shouldStack != isStacked else { return }
        isStacked = shouldStack
        stackDivider.isHidden = !shouldStack
        NSLayoutConstraint.deactivate(shouldStack ? wideConstraints : stackedConstraints)
        NSLayoutConstraint.activate(shouldStack ? stackedConstraints : wideConstraints)
    }
}
