import AppKit

/// Dedicated page view for Artist, Album, Candidate Picker, and Unavailable
/// routes inside `MusicDetailView`. Renders the hero card, KPI strip, notes,
/// scope footer, and bento section cards.
final class ArtistAlbumDetailPageView: NSStackView {
    let heroCard = AppSurfaceView()
    let heroWash = HeroAmbientWashView(cornerRadius: 15)
    let backButton = NSButton(title: "‹ Back", target: nil, action: nil)
    let eyebrowLabel = NSTextField(labelWithString: "")
    let closeButton = HomeLinkButton(title: "", target: nil, action: nil)
    let scopeBar = NSView()
    let scopeLabel = NSTextField(labelWithString: "")
    let exploreButton = HomeLinkButton(title: "Explore more", target: nil, action: nil)
    let identityRow = NSView()
    let cover = AlbumArtView(cornerStyle: .rounded(radius: 10))
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let heroPillsStack = NSStackView()
    let actionRow = NSStackView()
    let kpiRow = NSStackView()
    let notesLabel = NSTextField(wrappingLabelWithString: "")
    let scopeBox = NSStackView()
    let coverageScopeLabel = NSTextField(wrappingLabelWithString: "")
    let coverageNoteLabel = NSTextField(wrappingLabelWithString: MusicDetailIndex.scopeNote)
    let sectionsStack = NSStackView()

    private(set) var navigationButtons: [MusicLinkButton] = []
    private(set) var candidateButtons: [MusicLinkButton] = []
    private(set) var actionButtons: [MusicLinkButton] = []

    var onBack: (() -> Void)?
    var onClose: (() -> Void)?
    var onNavigate: ((MusicRoute) -> Void)?
    var onOpenSongs: ((MusicSongsAction) -> Void)?
    var onExploreMore: (() -> Void)?

    var isSidebarMode = false {
        didSet {
            guard oldValue != isSidebarMode else { return }
            closeButton.isHidden = !isSidebarMode
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        orientation = .vertical
        alignment = .leading
        spacing = 14
        buildLayout()
        closeButton.isHidden = !isSidebarMode
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Build

    private func buildLayout() {
        backButton.isBordered = false
        backButton.bezelStyle = .inline
        backButton.setButtonType(.momentaryChange)
        backButton.focusRingType = .exterior
        backButton.attributedTitle = NSAttributedString(string: "‹ Back", attributes: [
            .font: Typography.system(12.5, .semibold),
            .foregroundColor: Theme.raspberryDeep
        ])
        backButton.contentTintColor = Theme.raspberryDeep
        backButton.target = self
        backButton.action = #selector(backPressed)
        backButton.identifier = NSUserInterfaceItemIdentifier("music-detail-back")
        backButton.setAccessibilityLabel("Back")
        backButton.toolTip = nil
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.isHidden = true

        eyebrowLabel.font = Typography.system(9.5, .semibold)
        eyebrowLabel.textColor = Theme.textTertiary
        eyebrowLabel.lineBreakMode = .byTruncatingTail
        eyebrowLabel.translatesAutoresizingMaskIntoConstraints = false

        let topSpacer = NSView()
        topSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        topSpacer.translatesAutoresizingMaskIntoConstraints = false

        MusicDetailUI.configureCloseButton(
            closeButton,
            identifier: "music-detail-close",
            target: self,
            action: #selector(closePressed)
        )

        let topRow = NSStackView(views: [backButton, eyebrowLabel, topSpacer, closeButton])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 10
        topRow.translatesAutoresizingMaskIntoConstraints = false

        heroCard.cornerRadius = 16
        heroCard.fillColor = Theme.surface
        heroCard.borderColor = Theme.borderSubtle
        heroCard.borderWidth = 1
        heroCard.shadowOpacity = 0
        heroCard.translatesAutoresizingMaskIntoConstraints = false
        heroCard.setAccessibilityRole(.group)
        heroCard.setAccessibilityLabel("Detail summary")

        heroCard.addSubview(heroWash)
        NSLayoutConstraint.activate([
            heroWash.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor),
            heroWash.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor),
            heroWash.topAnchor.constraint(equalTo: heroCard.topAnchor),
            heroWash.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor)
        ])

        let heroStack = NSStackView()
        heroStack.orientation = .vertical
        heroStack.alignment = .leading
        heroStack.spacing = 12
        heroStack.translatesAutoresizingMaskIntoConstraints = false
        heroCard.addSubview(heroStack)
        NSLayoutConstraint.activate([
            heroStack.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor, constant: 20),
            heroStack.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor, constant: -20),
            heroStack.topAnchor.constraint(equalTo: heroCard.topAnchor, constant: 16),
            heroStack.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: -16)
        ])

        heroStack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        MusicDetailUI.buildScopeBar(
            scopeBar,
            label: scopeLabel,
            button: exploreButton,
            identifier: "music-detail-explore-more",
            target: self,
            action: #selector(exploreMorePressed)
        )
        heroStack.addArrangedSubview(scopeBar)
        scopeBar.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        identityRow.translatesAutoresizingMaskIntoConstraints = false
        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.setAccessibilityElement(true)
        identityRow.addSubview(cover)

        titleLabel.font = Typography.system(26, .bold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.maximumNumberOfLines = 3
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.usesSingleLineMode = false
        titleLabel.cell?.wraps = true
        titleLabel.cell?.isScrollable = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = Typography.system(12.5, .regular)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.maximumNumberOfLines = 4
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.usesSingleLineMode = false
        subtitleLabel.cell?.wraps = true
        subtitleLabel.cell?.isScrollable = false
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        identityRow.addSubview(titleStack)

        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: identityRow.leadingAnchor),
            cover.topAnchor.constraint(equalTo: identityRow.topAnchor),
            cover.widthAnchor.constraint(equalToConstant: 76),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            identityRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 76),

            titleStack.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 14),
            titleStack.trailingAnchor.constraint(equalTo: identityRow.trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: identityRow.topAnchor),
            titleStack.bottomAnchor.constraint(lessThanOrEqualTo: identityRow.bottomAnchor),
            titleLabel.widthAnchor.constraint(equalTo: titleStack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: titleStack.widthAnchor)
        ])
        let hugCover = identityRow.bottomAnchor.constraint(equalTo: cover.bottomAnchor)
        hugCover.priority = .init(749)
        hugCover.isActive = true
        let hugTitle = identityRow.bottomAnchor.constraint(equalTo: titleStack.bottomAnchor)
        hugTitle.priority = .init(748)
        hugTitle.isActive = true

        heroStack.addArrangedSubview(identityRow)
        identityRow.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        heroPillsStack.orientation = .horizontal
        heroPillsStack.alignment = .centerY
        heroPillsStack.spacing = 8
        heroPillsStack.translatesAutoresizingMaskIntoConstraints = false
        heroPillsStack.isHidden = true
        heroStack.addArrangedSubview(heroPillsStack)
        let pillsTrailing = heroPillsStack.trailingAnchor.constraint(lessThanOrEqualTo: heroStack.trailingAnchor)
        pillsTrailing.priority = .init(999)
        pillsTrailing.isActive = true

        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 14
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.isHidden = true
        heroStack.addArrangedSubview(actionRow)
        actionRow.widthAnchor.constraint(equalTo: heroStack.widthAnchor).isActive = true

        notesLabel.font = Typography.system(11.5, .regular)
        notesLabel.textColor = Theme.textTertiary
        notesLabel.maximumNumberOfLines = 0
        notesLabel.lineBreakMode = .byWordWrapping
        notesLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notesLabel.translatesAutoresizingMaskIntoConstraints = false
        notesLabel.isHidden = true

        coverageScopeLabel.font = Typography.system(11.5, .medium)
        coverageScopeLabel.textColor = Theme.textSecondary
        coverageScopeLabel.maximumNumberOfLines = 0
        coverageScopeLabel.lineBreakMode = .byWordWrapping
        coverageScopeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coverageScopeLabel.translatesAutoresizingMaskIntoConstraints = false
        coverageScopeLabel.isHidden = true

        coverageNoteLabel.font = Typography.system(11, .regular)
        coverageNoteLabel.textColor = Theme.textTertiary
        coverageNoteLabel.maximumNumberOfLines = 0
        coverageNoteLabel.lineBreakMode = .byWordWrapping
        coverageNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coverageNoteLabel.translatesAutoresizingMaskIntoConstraints = false

        scopeBox.orientation = .vertical
        scopeBox.alignment = .leading
        scopeBox.spacing = 3
        scopeBox.translatesAutoresizingMaskIntoConstraints = false
        scopeBox.addArrangedSubview(coverageScopeLabel)
        scopeBox.addArrangedSubview(coverageNoteLabel)
        coverageScopeLabel.widthAnchor.constraint(equalTo: scopeBox.widthAnchor).isActive = true
        coverageNoteLabel.widthAnchor.constraint(equalTo: scopeBox.widthAnchor).isActive = true

        kpiRow.orientation = .horizontal
        kpiRow.alignment = .top
        kpiRow.distribution = .fillEqually
        kpiRow.spacing = 12
        kpiRow.translatesAutoresizingMaskIntoConstraints = false
        kpiRow.isHidden = true

        sectionsStack.orientation = .vertical
        sectionsStack.alignment = .leading
        sectionsStack.spacing = 12
        sectionsStack.translatesAutoresizingMaskIntoConstraints = false

        for view in [heroCard, kpiRow, notesLabel, scopeBox, sectionsStack] {
            MusicDetailUI.appendFullWidth(view, to: self)
        }
    }

    // MARK: Reset & scope

    func reset() {
        for view in actionRow.arrangedSubviews {
            actionRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in sectionsStack.arrangedSubviews {
            sectionsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in heroPillsStack.arrangedSubviews {
            heroPillsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in kpiRow.arrangedSubviews {
            kpiRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        heroCard.isHidden = false
        scopeBox.isHidden = false
        sectionsStack.isHidden = false
        actionRow.isHidden = true
        heroPillsStack.isHidden = true
        kpiRow.isHidden = true
        navigationButtons.removeAll()
        candidateButtons.removeAll()
        actionButtons.removeAll()
        identityRow.isHidden = false
        cover.isHidden = false
        cover.cornerStyle = .rounded(radius: 10)
        cover.display(using: nil)
        cover.monogram = ""
        cover.toolTip = nil
        cover.accessibilityText = nil
        notesLabel.stringValue = ""
        notesLabel.isHidden = true
        titleLabel.stringValue = ""
        subtitleLabel.stringValue = ""
        eyebrowLabel.stringValue = ""
    }

    func updateScopeBar(activeScope: MusicDetailScope) {
        let showBar = !activeScope.isAllTime
        scopeBar.isHidden = !showBar
        exploreButton.isHidden = true
        if showBar {
            scopeLabel.stringValue = "Showing \(activeScope.label)"
        }
    }

    func updateCoverage(text: String, toolTip: String?) {
        coverageScopeLabel.stringValue = text
        coverageScopeLabel.toolTip = toolTip
        coverageScopeLabel.setAccessibilityHelp(toolTip)
        coverageScopeLabel.isHidden = false
        coverageNoteLabel.isHidden = true
    }

    func refreshAppearance() {
        MusicDetailUI.refreshBentoAppearance(in: self)
    }

    // MARK: Render artist

    func renderArtist(_ page: MusicArtistPage, covers: CoverLibrary?, canGoBack: Bool) {
        reset()
        backButton.isHidden = !canGoBack
        setEyebrow("Artists")
        titleLabel.stringValue = page.name
        titleLabel.toolTip = page.name
        let activity = page.dashboardStatus == .available ? page.playActivity : nil
        let songs = page.songsStatus == .available ? page.songs : []
        let albums = page.daysStatus == .available ? page.albums : []
        subtitleLabel.stringValue = [
            page.songsStatus == .available ? "\(songs.count) \(songs.count == 1 ? "song" : "songs")" : nil,
            page.daysStatus == .available ? "\(albums.count) \(albums.count == 1 ? "album" : "albums")" : nil
        ].compactMap { $0 }.joined(separator: " · ")

        cover.cornerStyle = .circular
        if let representative = page.songs.first {
            let artistName = representative.artist ?? page.name
            cover.display(using: covers, id: representative.id, title: representative.title, artist: artistName)
            cover.toolTip = "Representative song cover: \(representative.title) · \(artistName)"
            cover.accessibilityText = "Representative song cover for \(representative.title) by \(artistName)"
        } else if let album = page.albums.first {
            let artistName = album.artist ?? page.name
            cover.display(using: covers, artist: album.artist, album: album.title)
            cover.toolTip = "Representative album cover: \(album.title) · \(artistName)"
            cover.accessibilityText = "Representative album cover for \(album.title) by \(artistName)"
        } else {
            cover.toolTip = "Cover for \(page.name)"
            cover.accessibilityText = "Cover for \(page.name)"
        }

        let songsAction = makeActionButton(
            title: "Open in Songs",
            accessibilityLabel: "Open songs by \(page.name) in Songs",
            toolTip: "Open the Songs section for this artist",
            identifier: "music-detail-open-songs"
        ) { [weak self] in
            self?.onOpenSongs?(MusicSongsAction(songID: nil, query: page.name))
        }
        actionRow.addArrangedSubview(songsAction)
        actionRow.isHidden = false

        let songMilliseconds = songs.reduce(Int64(0)) { $0 + $1.totalMilliseconds }
        let songPlays = songs.reduce(0) { $0 + $1.totalPlays }
        let albumMilliseconds = albums.reduce(Int64(0)) { $0 + $1.observedMilliseconds }

        let playtimeValue: String
        let playtimeDetail: String
        if let activity {
            playtimeValue = FormatSupport.formatDuration(milliseconds: activity.creditedMilliseconds)
            playtimeDetail = "credited to artist"
        } else if !songs.isEmpty {
            playtimeValue = FormatSupport.formatDuration(milliseconds: songMilliseconds)
            playtimeDetail = "matched songs only"
        } else {
            playtimeValue = "—"
            playtimeDetail = "unavailable"
        }
        let playsValue = songs.isEmpty ? "—" : FormatSupport.groupedInteger(songPlays)
        let activeDaysValue = activity.map { FormatSupport.groupedInteger($0.activeDayCount) } ?? "—"
        let firstValue: String
        let firstDetail: String
        if let first = activity?.firstDayISO {
            firstValue = MusicDetailUI.dateText(first)
            if let last = activity?.lastDayISO {
                firstDetail = "to \(MusicDetailUI.dateText(last))"
            } else {
                firstDetail = "Play Activity"
            }
        } else {
            firstValue = "—"
            firstDetail = "unavailable"
        }
        setKPIs([
            MusicDetailUI.makeKPICard(title: "Total Playtime", value: playtimeValue, detail: playtimeDetail, toolTip: activity == nil ? "Matched song time from listening.duckdb" : "Credited playtime from listening.duckdb"),
            MusicDetailUI.makeKPICard(title: "Total Plays", value: playsValue, detail: songs.isEmpty ? "unavailable" : "matched songs", toolTip: "Sum of songs matched to this artist in listening.duckdb"),
            MusicDetailUI.makeKPICard(title: "Active Days", value: activeDaysValue, detail: activity == nil ? "unavailable" : "with listening", toolTip: "Active days with credited Play Activity"),
            MusicDetailUI.makeKPICard(title: "First Listened", value: firstValue, detail: firstDetail, toolTip: "First credited Play Activity day")
        ])

        var albumBody: [NSView] = []
        if page.daysStatus != .available {
            albumBody.append(MusicDetailUI.stateLabel("Unavailable — \(page.daysStatus.description(for: "Day detail")) Album credits need day-detail rows."))
        } else if page.albums.isEmpty {
            albumBody.append(MusicDetailUI.stateLabel("No album credits in listening.duckdb match this artist."))
        } else {
            let limit = 10
            for (index, album) in page.albums.prefix(limit).enumerated() {
                let button = makeNavigationButton(
                    title: album.title,
                    accessibilityLabel: "Album \(album.title) by \(album.artist ?? "artist not credited")",
                    route: album.route,
                    identifier: "music-detail-album-\(album.title)"
                )
                let meta = MusicDetailUI.metaLabel("\(FormatSupport.formatDuration(milliseconds: album.observedMilliseconds)) observed · \(album.observedDayCount) \(album.observedDayCount == 1 ? "day" : "days") · \(album.trackCount) \(album.trackCount == 1 ? "track" : "tracks")")
                let fraction = albumMilliseconds > 0
                    ? min(1, max(0, Double(album.observedMilliseconds) / Double(albumMilliseconds)))
                    : 0
                albumBody.append(MusicDetailUI.makeRankedRow(
                    rank: index + 1,
                    titleView: button,
                    meta: meta,
                    covers: covers,
                    artwork: RankedRowArtwork(
                        id: album.representativeSongID,
                        title: album.representativeSongTitle ?? album.title,
                        artist: album.artist ?? page.name,
                        album: album.title
                    ),
                    shareFraction: fraction,
                    color: Theme.raspberry,
                    shareToolTip: "Share of observed album time for this artist"
                ))
            }
            if page.albums.count > limit {
                albumBody.append(MusicDetailUI.stateLabel("Showing top \(limit) of \(page.albums.count) observed albums."))
            }
        }

        var songBody: [NSView] = []
        if page.songsStatus != .available {
            songBody.append(MusicDetailUI.stateLabel("Unavailable — \(page.songsStatus.description(for: "Songs data")) Run `just songs` to generate song history."))
        } else if page.songs.isEmpty {
            songBody.append(MusicDetailUI.stateLabel("No songs in listening.duckdb credit this artist."))
        } else {
            let limit = 10
            for (index, song) in page.songs.prefix(limit).enumerated() {
                let button = makeNavigationButton(
                    title: song.title,
                    accessibilityLabel: "Song \(song.title) by \(song.artist ?? "artist not listed")",
                    route: song.route,
                    identifier: "music-detail-song-\(song.id)"
                )
                let meta = MusicDetailUI.metaLabel("\(song.totalPlays) \(song.totalPlays == 1 ? "play" : "plays") · \(song.totalSkips) \(song.totalSkips == 1 ? "skip" : "skips") · \(FormatSupport.formatDuration(milliseconds: song.totalMilliseconds))")
                let fraction = songMilliseconds > 0
                    ? min(1, max(0, Double(song.totalMilliseconds) / Double(songMilliseconds)))
                    : 0
                songBody.append(MusicDetailUI.makeRankedRow(
                    rank: index + 1,
                    titleView: button,
                    meta: meta,
                    covers: covers,
                    artwork: RankedRowArtwork(id: song.id, title: song.title, artist: song.artist ?? page.name, album: nil),
                    shareFraction: fraction,
                    color: Theme.raspberry,
                    shareToolTip: "Share of listening.duckdb song time matched to this artist"
                ))
            }
            if page.songs.count > limit {
                songBody.append(MusicDetailUI.stateLabel("Showing top \(limit) of \(page.songs.count) songs."))
            }
        }

        let albumsCard = MusicDetailUI.makeBentoCard(title: "Top Albums", body: albumBody)
        albumsCard.toolTip = "listening.duckdb · observed album + credited artist rows"
        let songsCard = MusicDetailUI.makeBentoCard(title: "Top Songs", body: songBody)
        songsCard.toolTip = "listening.duckdb · Daily Tracks plays, skips and time"
        let columns = AdaptiveCardPairView(first: albumsCard, second: songsCard)
        columns.translatesAutoresizingMaskIntoConstraints = false
        MusicDetailUI.appendFullWidth(columns, to: sectionsStack)

        var summaryBody: [NSView] = []
        if page.dashboardStatus != .available {
            summaryBody.append(MusicDetailUI.stateLabel("Unavailable — Play Activity could not be loaded from listening.duckdb."))
        } else if let activity = page.playActivity {
            if activity.topGenres.isEmpty {
                summaryBody.append(MusicDetailUI.stateLabel("No genre credits recorded for this artist."))
            } else {
                for genre in activity.topGenres.prefix(4) {
                    summaryBody.append(MusicDetailUI.makeShareBarMetricRow(
                        title: genre.name,
                        value: FormatSupport.formatDuration(milliseconds: genre.milliseconds),
                        fraction: genre.share,
                        color: Theme.raspberry
                    ))
                }
                if activity.hasUnknownGenreTime {
                    summaryBody.append(MusicDetailUI.stateLabel("Some credited rows have no genre tag."))
                }
            }
        } else {
            summaryBody.append(MusicDetailUI.stateLabel("No credited Play Activity rows match this artist."))
        }
        let summaryCard = MusicDetailUI.makeBentoCard(title: "Genres", body: summaryBody)
        summaryCard.toolTip = "listening.duckdb · credited time and genres · all-history"
        MusicDetailUI.appendFullWidth(summaryCard, to: sectionsStack)

        titleLabel.toolTip = ([titleLabel.stringValue] + page.notes).joined(separator: "\n")
        setAccessibilityLabel("Artist detail for \(page.name)")
    }

    // MARK: Render album

    func renderAlbum(_ page: MusicAlbumPage, covers: CoverLibrary?, canGoBack: Bool) {
        reset()
        backButton.isHidden = !canGoBack
        setEyebrow("Albums")
        titleLabel.stringValue = page.title
        titleLabel.toolTip = page.title
        let artistText = page.artist ?? "Artist not credited"
        subtitleLabel.stringValue = artistText

        cover.cornerStyle = .rounded(radius: 10)
        if let representative = page.tracks.lazy.compactMap({ track -> (id: String, title: String, artist: String?)? in
            if case let .resolved(id, title, artist, _) = track.songResolution {
                return (id, title, artist)
            }
            return nil
        }).first {
            cover.display(
                using: covers,
                id: representative.id,
                title: representative.title,
                artist: representative.artist ?? page.artist,
                album: page.title
            )
        } else {
            cover.display(using: covers, artist: page.artist, album: page.title)
        }
        let coverMessage = "Album cover or representative artwork for \(page.title) · \(artistText)"
        cover.toolTip = coverMessage
        cover.accessibilityText = coverMessage

        if let artistRoute = page.artistRoute, let artist = page.artist {
            let artistButton = makeNavigationButton(
                title: "Artist: \(artist)",
                accessibilityLabel: "View artist \(artist)",
                toolTip: "Open the artist page for \(artist)",
                route: artistRoute,
                identifier: "music-detail-artist-link"
            )
            actionRow.addArrangedSubview(artistButton)
        }
        let songsAction = makeActionButton(
            title: "Open in Songs",
            accessibilityLabel: "Open Songs to search for tracks from \(page.title)",
            toolTip: "Open the Songs section",
            identifier: "music-detail-open-songs"
        ) { [weak self] in
            self?.onOpenSongs?(MusicSongsAction(songID: nil, query: page.title))
        }
        actionRow.addArrangedSubview(songsAction)
        actionRow.isHidden = false

        let playtimeValue = FormatSupport.formatDuration(milliseconds: page.observedMilliseconds)
        let observedDaysValue = FormatSupport.groupedInteger(page.observedDayCount)
        let playsKPI = MusicDetailUI.kpiCounter(page.plays, noun: "play")
        let firstObserved = page.firstObservedDate.isEmpty ? "—" : MusicDetailUI.dateText(page.firstObservedDate)
        let firstDetail: String
        if !page.lastObservedDate.isEmpty {
            firstDetail = "to \(MusicDetailUI.dateText(page.lastObservedDate))"
        } else if !page.firstObservedDate.isEmpty {
            firstDetail = "daily history"
        } else {
            firstDetail = "unavailable"
        }

        setKPIs([
            MusicDetailUI.makeKPICard(title: "Total Playtime", value: playtimeValue, detail: "recorded time", toolTip: "Observed album time in listening.duckdb"),
            MusicDetailUI.makeKPICard(title: "Total Plays", value: playsKPI.value, detail: page.plays.state == .complete ? "total plays" : playsKPI.detail, toolTip: playsKPI.help),
            MusicDetailUI.makeKPICard(title: "Active Days", value: observedDaysValue, detail: "with listening", toolTip: "Days with observed rows for this album"),
            MusicDetailUI.makeKPICard(title: "First Played", value: firstObserved, detail: firstDetail, toolTip: "First and last observed dates for this album")
        ])

        var trackBody: [NSView] = []
        if page.tracks.isEmpty {
            trackBody.append(MusicDetailUI.stateLabel("No titled tracks recorded for this album yet."))
        } else {
            trackBody.append(MusicDetailUI.makeTrackColumnHeader())
            for (index, track) in page.tracks.enumerated() {
                let titleView: NSView
                switch track.songResolution {
                case .resolved(let id, let title, let artist, let route):
                    titleView = makeNavigationButton(
                        title: title,
                        accessibilityLabel: "Song \(title) by \(artist ?? "artist not listed")",
                        route: route,
                        identifier: "music-detail-track-\(id)"
                    )
                case .ambiguous(let route, let count):
                    titleView = makeNavigationButton(
                        title: track.title,
                        accessibilityLabel: "Choose among \(count) matching songs for \(track.title)",
                        toolTip: "\(count) songs in listening.duckdb match this title; choose one",
                        route: route,
                        identifier: "music-detail-track-ambiguous"
                    )
                case .notInSongs, .songsUnavailable:
                    titleView = MusicDetailUI.stateTitleLabel(track.title)
                }
                let datesText: String
                if !track.firstObservedDate.isEmpty, !track.lastObservedDate.isEmpty {
                    if track.firstObservedDate == track.lastObservedDate {
                        datesText = MusicDetailUI.dateText(track.firstObservedDate)
                    } else {
                        datesText = "\(MusicDetailUI.dateText(track.firstObservedDate)) – \(MusicDetailUI.dateText(track.lastObservedDate))"
                    }
                } else {
                    datesText = ""
                }
                var parts: [String] = [
                    FormatSupport.formatDuration(milliseconds: track.observedMilliseconds),
                    "\(track.observedDayCount) \(track.observedDayCount == 1 ? "day" : "days")",
                    MusicDetailUI.counterText(track.plays, noun: "play"),
                    MusicDetailUI.counterText(track.skips, noun: "skip")
                ]
                if !datesText.isEmpty { parts.append(datesText) }
                switch track.songResolution {
                case .notInSongs:
                    parts.append("Not in song history")
                case .songsUnavailable:
                    parts.append("Song link unavailable")
                case .ambiguous(_, let count):
                    parts.append("\(count) song matches")
                case .resolved:
                    break
                }
                let meta = MusicDetailUI.metaLabel(parts.joined(separator: " · "))
                let fraction = page.observedMilliseconds > 0
                    ? min(1, max(0, Double(track.observedMilliseconds) / Double(page.observedMilliseconds)))
                    : 0
                trackBody.append(MusicDetailUI.makeRankedRow(
                    rank: index + 1,
                    titleView: titleView,
                    meta: meta,
                    shareFraction: fraction,
                    color: Theme.raspberry,
                    shareToolTip: "Share of observed album time",
                    trailingValue: MusicDetailUI.trackSkipRate(plays: track.plays, skips: track.skips),
                    trailingWidth: 72
                ))
            }
        }
        let tracksCard = MusicDetailUI.makeBentoCard(title: "Tracks", body: trackBody)
        tracksCard.toolTip = "listening.duckdb · observed titles for this album credit"
        MusicDetailUI.appendFullWidth(tracksCard, to: sectionsStack)

        var coverageBody: [NSView] = []
        coverageBody.append(MusicDetailUI.metricRow("Skips", MusicDetailUI.counterText(page.skips, noun: "skip")))
        if page.untitledRowCount > 0 {
            coverageBody.append(MusicDetailUI.stateLabel("\(page.untitledRowCount) \(page.untitledRowCount == 1 ? "row" : "rows") lack a title and are included in observed time but not listed as tracks."))
        }
        let coverageCard = MusicDetailUI.makeBentoCard(title: "Listening details", body: coverageBody)
        coverageCard.toolTip = "listening.duckdb · \(page.artist ?? "No credited artist")"
        MusicDetailUI.appendFullWidth(coverageCard, to: sectionsStack)

        titleLabel.toolTip = ([titleLabel.stringValue] + page.notes).joined(separator: "\n")
        setAccessibilityLabel("Album detail for \(page.title) by \(artistText)")
    }

    // MARK: Render candidate pickers

    func renderSongChoices(
        title: String,
        artist: String?,
        candidates: [MusicSongCandidate],
        canGoBack: Bool,
        covers: CoverLibrary? = nil
    ) {
        reset()
        backButton.isHidden = !canGoBack
        setEyebrow("Song matches")
        identityRow.isHidden = false
        cover.isHidden = true
        titleLabel.stringValue = "Multiple songs match"
        titleLabel.toolTip = title
        let artistSuffix = artist.map { " by \($0)" } ?? ""
        subtitleLabel.stringValue = "\(candidates.count) songs match \"\(title)\"\(artistSuffix). Choose the exact song; similar titles are never merged."

        let rowStack = NSStackView()
        rowStack.orientation = .vertical
        rowStack.alignment = .leading
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        for candidate in candidates {
            let button = makeNavigationButton(
                title: "\(candidate.title) — \(candidate.artist ?? "Artist not listed")",
                accessibilityLabel: candidate.chooserAccessibilityLabel,
                toolTip: "Choose \(candidate.title) by \(candidate.artist ?? "artist not listed") · \(candidate.chooserMetadataText)",
                route: candidate.route,
                identifier: "music-detail-song-candidate-\(candidate.id)"
            )
            button.setAccessibilityHelp("Song ID \(candidate.id)")
            candidateButtons.append(button)
            let meta = MusicDetailUI.metaLabel(candidate.chooserMetadataText)
            meta.toolTip = candidate.chooserMetadataText
            let row = makeSongCandidateRow(candidate: candidate, button: button, meta: meta, covers: covers)
            MusicDetailUI.appendFullWidth(row, to: rowStack)
        }
        let choiceCard = MusicDetailUI.makeBentoCard(
            title: "Choose a song",
            source: "listening.duckdb · exact song ID stays distinct",
            body: [rowStack]
        )
        MusicDetailUI.appendFullWidth(choiceCard, to: sectionsStack)
        setAccessibilityLabel("Multiple songs match \(title)")
    }

    private func makeSongCandidateRow(
        candidate: MusicSongCandidate,
        button: MusicLinkButton,
        meta: NSTextField,
        covers: CoverLibrary?
    ) -> NSView {
        let thumb = AlbumArtView(cornerStyle: .rounded(radius: 6))
        thumb.translatesAutoresizingMaskIntoConstraints = false
        thumb.display(using: nil, id: candidate.displayCatalogID, title: candidate.title, artist: candidate.artist, album: candidate.displayAlbumTitle)
        if let covers {
            let catalogID = candidate.displayCatalogID
            let title = candidate.title
            let artist = candidate.artist
            let album = candidate.displayAlbumTitle
            // Local artwork only: chooser rendering never initiates live lookups.
            Task { @MainActor [weak thumb] in
                guard let thumb, !Task.isCancelled else { return }
                if let image = await covers.localImage(id: catalogID, title: title, artist: artist, album: album) {
                    guard !Task.isCancelled else { return }
                    thumb.artwork = image
                }
            }
        }
        NSLayoutConstraint.activate([
            thumb.widthAnchor.constraint(equalToConstant: 40),
            thumb.heightAnchor.constraint(equalToConstant: 40)
        ])
        let textStack = MusicDetailUI.linkRow(button: button, meta: meta)
        let row = NSStackView(views: [thumb, textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        textStack.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -50).isActive = true
        return row
    }

    func renderAlbumChoices(title: String, candidates: [MusicAlbumCandidate], canGoBack: Bool) {
        reset()
        backButton.isHidden = !canGoBack
        setEyebrow("Album matches")
        identityRow.isHidden = false
        cover.isHidden = true
        titleLabel.stringValue = "Multiple albums match"
        titleLabel.toolTip = title
        subtitleLabel.stringValue = "\(candidates.count) observed albums share the title \"\(title)\" across different credited artists. Choose an album; credits are never merged."

        let rowStack = NSStackView()
        rowStack.orientation = .vertical
        rowStack.alignment = .leading
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        for candidate in candidates {
            let button = makeNavigationButton(
                title: "\(candidate.title) — \(candidate.artist ?? "Artist not credited")",
                accessibilityLabel: "Choose album \(candidate.title) by \(candidate.artist ?? "artist not credited")",
                toolTip: "Choose \(candidate.title) by \(candidate.artist ?? "artist not credited")",
                route: candidate.route,
                identifier: "music-detail-album-candidate"
            )
            candidateButtons.append(button)
            let meta = MusicDetailUI.metaLabel("\(FormatSupport.formatDuration(milliseconds: candidate.observedMilliseconds)) observed · \(candidate.observedDayCount) \(candidate.observedDayCount == 1 ? "day" : "days") · \(candidate.trackCount) \(candidate.trackCount == 1 ? "track" : "tracks")")
            MusicDetailUI.appendFullWidth(MusicDetailUI.linkRow(button: button, meta: meta), to: rowStack)
        }
        let choiceCard = MusicDetailUI.makeBentoCard(
            title: "Choose an album",
            source: "From daily listening history",
            body: [rowStack]
        )
        MusicDetailUI.appendFullWidth(choiceCard, to: sectionsStack)
        setAccessibilityLabel("Multiple albums match \(title)")
    }

    // MARK: Render unavailable

    func renderUnavailable(_ page: MusicUnavailablePage, canGoBack: Bool) {
        reset()
        backButton.isHidden = !canGoBack
        setEyebrow("\(page.kind.title) unavailable")
        identityRow.isHidden = false
        cover.isHidden = true
        titleLabel.stringValue = page.title
        titleLabel.toolTip = page.title
        subtitleLabel.stringValue = page.message
        setNotes(page.notes)
        switch page.reason {
        case .notFound:
            setAccessibilityLabel("\(page.kind.title) not found: \(page.title). \(page.message)")
        case .sourcesUnavailable:
            setAccessibilityLabel("\(page.kind.title) unavailable: \(page.title). \(page.message)")
        case .invalidReference:
            setAccessibilityLabel("\(page.kind.title) link unavailable. \(page.message)")
        case .ambiguous:
            setAccessibilityLabel("\(page.kind.title) is ambiguous. \(page.message)")
        }
    }

    // MARK: Optimistic previews

    func renderArtistPreview(name: String, scope: MusicDetailScope, covers: CoverLibrary?) {
        reset()
        updateScopeBar(activeScope: scope)
        setEyebrow("Artists")
        titleLabel.stringValue = name
        subtitleLabel.stringValue = "Loading details…"
        cover.cornerStyle = .circular
        cover.display(using: covers, artist: name)
        scopeBox.isHidden = true
    }

    func renderAlbumPreview(title: String, artist: String?, scope: MusicDetailScope, covers: CoverLibrary?) {
        reset()
        updateScopeBar(activeScope: scope)
        setEyebrow("Albums")
        titleLabel.stringValue = title
        subtitleLabel.stringValue = [artist, "Loading details…"].compactMap { $0 }.joined(separator: " · ")
        cover.cornerStyle = .rounded(radius: 10)
        cover.display(using: covers, artist: artist, album: title)
        scopeBox.isHidden = true
    }

    // MARK: Private helpers

    private func setEyebrow(_ text: String) {
        let attributed = NSMutableAttributedString()
        let parts = text.components(separatedBy: " › ")
        for (idx, part) in parts.enumerated() {
            let isLast = idx == parts.count - 1
            attributed.append(NSAttributedString(string: part, attributes: [
                .font: Typography.system(12.5, isLast ? .semibold : .medium),
                .foregroundColor: isLast ? Theme.textPrimary : Theme.raspberryDeep
            ]))
            if !isLast {
                attributed.append(NSAttributedString(string: "  ›  ", attributes: [
                    .font: Typography.system(12.5, .regular),
                    .foregroundColor: Theme.textTertiary
                ]))
            }
        }
        eyebrowLabel.attributedStringValue = attributed
    }

    private func setNotes(_ notes: [String]) {
        let unique = notes.filter { !$0.isEmpty }
        guard !unique.isEmpty else {
            notesLabel.stringValue = ""
            notesLabel.isHidden = true
            return
        }
        notesLabel.stringValue = unique.joined(separator: "\n")
        notesLabel.toolTip = notesLabel.stringValue
        notesLabel.isHidden = false
    }

    private func setKPIs(_ cards: [NSView]) {
        for view in kpiRow.arrangedSubviews {
            kpiRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !cards.isEmpty else {
            kpiRow.isHidden = true
            return
        }
        if isSidebarMode && cards.count > 2 {
            kpiRow.orientation = .vertical
            kpiRow.alignment = .leading
            kpiRow.distribution = .fill
            kpiRow.spacing = 10
            var index = 0
            while index < cards.count {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .top
                row.distribution = .fillEqually
                row.spacing = 10
                row.translatesAutoresizingMaskIntoConstraints = false
                for card in cards[index..<min(index + 2, cards.count)] {
                    card.translatesAutoresizingMaskIntoConstraints = false
                    row.addArrangedSubview(card)
                }
                kpiRow.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: kpiRow.widthAnchor).isActive = true
                index += 2
            }
        } else {
            kpiRow.orientation = .horizontal
            kpiRow.alignment = .top
            kpiRow.distribution = .fillEqually
            kpiRow.spacing = 12
            for card in cards {
                card.translatesAutoresizingMaskIntoConstraints = false
                kpiRow.addArrangedSubview(card)
            }
        }
        kpiRow.isHidden = false
    }

    private func makeNavigationButton(
        title: String,
        accessibilityLabel: String,
        toolTip: String? = nil,
        route: MusicRoute,
        identifier: String? = nil
    ) -> MusicLinkButton {
        let button = MusicLinkButton(
            title: title,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip ?? title,
            identifier: identifier
        )
        button.route = route
        button.onClick = { [weak self] in
            self?.onNavigate?(route)
        }
        navigationButtons.append(button)
        return button
    }

    private func makeActionButton(
        title: String,
        accessibilityLabel: String,
        toolTip: String? = nil,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) -> MusicLinkButton {
        let button = MusicLinkButton(
            title: title,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip ?? title,
            identifier: identifier,
            color: Theme.raspberryDeep,
            fontSize: 12.5,
            weight: .semibold
        )
        button.onClick = action
        actionButtons.append(button)
        return button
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

private final class AdaptiveCardPairView: NSStackView {
    private let firstCard: NSView
    private let secondCard: NSView
    private lazy var firstWidth = firstCard.widthAnchor.constraint(equalTo: widthAnchor)
    private lazy var secondWidth = secondCard.widthAnchor.constraint(equalTo: widthAnchor)

    init(first: NSView, second: NSView) {
        firstCard = first
        secondCard = second
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .top
        distribution = .fillEqually
        spacing = 14
        firstWidth.priority = .init(999)
        secondWidth.priority = .init(999)
        addArrangedSubview(first)
        addArrangedSubview(second)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let shouldStack = bounds.width > 0 && bounds.width < 640
        if shouldStack != (orientation == .vertical) {
            if !shouldStack {
                firstWidth.isActive = false
                secondWidth.isActive = false
            }
            orientation = shouldStack ? .vertical : .horizontal
            alignment = shouldStack ? .leading : .top
            distribution = shouldStack ? .fill : .fillEqually
            if shouldStack {
                firstWidth.isActive = true
                secondWidth.isActive = true
            }
        }
        super.layout()
    }
}
