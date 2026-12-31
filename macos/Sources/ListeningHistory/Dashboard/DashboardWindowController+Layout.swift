import AppKit

extension DashboardWindowController {

    func buildErrorUI(message: String) {
        guard let content = window?.contentView else { return }

        let card = CardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(card)

        let title = NSTextField(labelWithString: "Dashboard Snapshot Not Loaded")
        title.font = FontSupport.system(size: 19, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.translatesAutoresizingMaskIntoConstraints = false

        let detail = NSTextField(wrappingLabelWithString: message)
        detail.font = FontSupport.system(size: 12.5)
        detail.textColor = Theme.textSecondary
        detail.alignment = .left
        detail.isSelectable = true
        detail.maximumNumberOfLines = 0
        detail.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSTextField(labelWithString: "No listening data is bundled with this app.")
        footer.font = FontSupport.system(size: 11.5, weight: .medium)
        footer.textColor = Theme.textTertiary
        footer.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(title)
        card.addSubview(detail)
        card.addSubview(footer)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 660),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 28),
            card.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -28),

            title.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 26),
            title.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -26),
            title.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),

            detail.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 26),
            detail.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -26),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),

            footer.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -26),
            footer.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 16),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20)
        ])
    }

    @objc func beginScrolling() {
        inspectorLayout.anchor = nil
        homeChartsPair.activityChart.suspendHover = true
        homeChartsPair.heatmap.suspendHover = true
        homeChartsPair.activityChart.clearHover()
        homeChartsPair.heatmap.clearHover()
        homeMetricsRow.suspendHover = true
        homeMetricsRow.clearHover()
        homeRankings.clearHover()
        homePlaylistsView.clearHover()
        for row in genreRowViews {
            row.suspendHover = true
            row.setHighlighted(false)
        }
    }

    @objc func endScrolling() {
        homeChartsPair.activityChart.suspendHover = false
        homeChartsPair.heatmap.suspendHover = false
        homeMetricsRow.suspendHover = false
        for row in genreRowViews { row.suspendHover = false }
    }


    func buildDashboardUI() {
        guard let content = window?.contentView else { return }

        let topBar = UnifiedTopBarView(
            backButton: navigation.backButton,
            forwardButton: navigation.forwardButton,
            collapseButton: navigation.collapseButton
        )
        populateTopBarDateMenu(homeHeaderView.dateButton)
        topBar.onSearchSubmit = { [weak self] query in
            self?.openSongs(with: MusicSongsAction(songID: nil, query: query))
        }
        if let window {
            topBar.attach(to: window)
        }
        topBar.setSectionTitle(currentSection.title, animated: false)
        content.addSubview(topBar.backdropView)
        unifiedTopBar = topBar
        (window as? DashboardWindow)?.topBar = topBar

        navigation.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(navigation)

        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.backgroundColorProvider = { Theme.canvas }
        detailContainer.clipsToBounds = true
        detailContainer.layer?.masksToBounds = true
        content.addSubview(detailContainer)

        let topGuide = content.safeAreaLayoutGuide.topAnchor
        NSLayoutConstraint.activate([
            topBar.backdropView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topBar.backdropView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            topBar.backdropView.topAnchor.constraint(equalTo: content.topAnchor),
            topBar.backdropView.bottomAnchor.constraint(equalTo: topGuide),

            navigation.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navigation.topAnchor.constraint(equalTo: topGuide),
            navigation.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            detailContainer.leadingAnchor.constraint(equalTo: navigation.trailingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: topGuide),
            detailContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        navigation.onPeriod = { [weak self] period in
            guard let self else { return }
            self.discardForwardDates()
            self.periodNavigation.clearDrill()
            if let period {
                // Entering a period context keeps Overview's own range + artist
                // filter saved for when we return.
                self.captureOverviewContextIfNeeded()
                self.store.selectPeriod(period)
            } else {
                self.restoreOverviewContext()
            }
            self.render(self.store.snapshot)
            self.saveSessionState()
            self.scrollDocument.scroll(.zero)
        }
        navigation.onSection = { [weak self] section in
            self?.show(section: section)
        }
        navigation.onSettings = { [weak self] in
            self?.onShowSettings?()
        }
        navigation.onSidebarCollapsedChanged = { [weak self] _ in
            guard let self else { return }
            // A manual toggle while the panel is open wins: never auto-restore or re-collapse.
            if !self.inspectorLayout.applyingSidebarChange, self.musicDetailCoordinator.isVisible {
                self.inspectorLayout.autoCollapsedSidebar = false
                self.inspectorLayout.userToggledSidebar = true
            }
            self.saveSessionState()
        }

        mainAreaContainer.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(mainAreaContainer)
        let trailingToDetail = mainAreaContainer.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor)
        mainAreaTrailingToDetail = trailingToDetail
        NSLayoutConstraint.activate([
            mainAreaContainer.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            trailingToDetail,
            mainAreaContainer.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            mainAreaContainer.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ])

        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        (window as? DashboardWindow)?.dashboardScrollView = scrollView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        mainAreaContainer.addSubview(scrollView)

        NotificationCenter.default.addObserver(
            self, selector: #selector(beginScrolling),
            name: NSScrollView.willStartLiveScrollNotification, object: scrollView
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(endScrolling),
            name: NSScrollView.didEndLiveScrollNotification, object: scrollView
        )

        // Dedicated section hosts fill the full detail container (no dashboard utility bar).
        let calendarHost = NSView()
        let songsHost = NSView()
        let libraryHost = NSView()
        let artistsHost = NSView()
        let albumsHost = NSView()
        for host in [calendarHost, songsHost, libraryHost, artistsHost, albumsHost] {
            host.translatesAutoresizingMaskIntoConstraints = false
            host.wantsLayer = true
            host.clipsToBounds = true
            host.layer?.masksToBounds = true
            host.isHidden = true
            mainAreaContainer.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: mainAreaContainer.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: mainAreaContainer.trailingAnchor),
                host.topAnchor.constraint(equalTo: mainAreaContainer.topAnchor),
                host.bottomAnchor.constraint(equalTo: mainAreaContainer.bottomAnchor)
            ])
        }
        self.calendarHost = calendarHost
        self.songsHost = songsHost
        self.libraryHost = libraryHost
        self.artistsHost = artistsHost
        self.albumsHost = albumsHost
        configureCalendarJournalHost(calendarHost)

        musicDetailHost.translatesAutoresizingMaskIntoConstraints = false
        musicDetailHost.backgroundColorProvider = { Theme.canvas }
        musicDetailHost.clipsToBounds = true
        musicDetailHost.layer?.masksToBounds = true
        musicDetailHost.isHidden = true
        detailContainer.addSubview(musicDetailHost)

        musicDetailDivider.translatesAutoresizingMaskIntoConstraints = false
        musicDetailDivider.isHidden = true
        detailContainer.addSubview(musicDetailDivider)

        let trailingToInspector = mainAreaContainer.trailingAnchor.constraint(equalTo: musicDetailHost.leadingAnchor)
        mainAreaTrailingToInspector = trailingToInspector
        // The host slides in by animating this constant (hidden = fully off to the right).
        let hostTrailing = musicDetailHost.trailingAnchor.constraint(
            equalTo: detailContainer.trailingAnchor, constant: Self.musicInspectorWidth)
        inspectorLayout.trailing = hostTrailing
        NSLayoutConstraint.activate([
            hostTrailing,
            musicDetailHost.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            musicDetailHost.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
            musicDetailHost.widthAnchor.constraint(equalToConstant: Self.musicInspectorWidth),

            musicDetailDivider.trailingAnchor.constraint(equalTo: musicDetailHost.leadingAnchor),
            musicDetailDivider.topAnchor.constraint(equalTo: musicDetailHost.topAnchor),
            musicDetailDivider.bottomAnchor.constraint(equalTo: musicDetailHost.bottomAnchor)
        ])
        musicDetailCoordinator.attach(hostView: musicDetailHost, covers: covers)
        musicDetailHost.addSubview(playlistDetailPanel)
        NSLayoutConstraint.activate([
            playlistDetailPanel.leadingAnchor.constraint(equalTo: musicDetailHost.leadingAnchor),
            playlistDetailPanel.trailingAnchor.constraint(equalTo: musicDetailHost.trailingAnchor),
            playlistDetailPanel.topAnchor.constraint(equalTo: musicDetailHost.topAnchor),
            playlistDetailPanel.bottomAnchor.constraint(equalTo: musicDetailHost.bottomAnchor)
        ])
        playlistDetailPanel.onClose = { [weak self] in self?.dismissMusicDetail() }
        playlistDetailPanel.onOpenSong = { [weak self] song in
            self?.musicDetailCoordinator.openSong(id: nil, title: song.title, artist: song.artist)
        }

        scrollDocument.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = scrollDocument

        homeRankings.onOpen = { [weak self] route in
            self?.openMusicDetail(route)
        }
        homeRankings.onSeeAll = { [weak self] kind in
            self?.openScopedFromRankings(kind)
        }
        homeMetricsRow.onOpenPlays = { [weak self] in
            self?.openScopedSongs(measure: .plays)
        }
        homeMetricsRow.onOpenSongs = { [weak self] in
            self?.openScopedSongs(measure: .songs)
        }
        homeMetricsRow.onOpenArtists = { [weak self] in
            self?.openScopedArtists(measure: .artists)
        }
        homeMetricsRow.onLoadCoverageBreakdown = { [weak self] scope in
            guard let sourcePath = self?.store.sourcePath,
                  let url = ListeningDatabaseLocation.url(beside: sourcePath) else {
                return .failure(.missingDatabase)
            }
            return await Task.detached(priority: .userInitiated) { () -> Result<ListeningActivityCoverageBreakdown, ListeningDatabaseError> in
                do {
                    let breakdown = try ListeningDatabase.withReadOnlySession(at: url) { session in
                        try session.activityCoverageBreakdown(query: scope.query)
                    }
                    return .success(breakdown)
                } catch let error as ListeningDatabaseError {
                    return .failure(error)
                } catch {
                    return .failure(.queryFailed)
                }
            }.value
        }
        homeChartsPair.activityChart.onSelectBucket = { [weak self] bucket in
            self?.openCalendar(for: bucket)
        }
        homePlaylistsView.onSeeAll = { [weak self] in
            self?.navigation.select(.library)
        }
        homePlaylistsView.onOpenPlaylist = { [weak self] playlist in
            self?.openPlaylistDetail(playlist)
        }
        homeRankings.onRecoveryAction = { [weak self] in
            guard let self else { return }
            if let year = self.homeYear {
                self.discardForwardDates()
                self.selectedDayISO = nil
                self.periodNavigation.clearDrill()
                self.store.selectPeriod(year)
                self.render(self.store.snapshot)
                self.saveSessionState()
            } else {
                self.setRange(.allTime)
            }
        }
        homeHeaderView.onClearArtistFilter = { [weak self] in
            _ = self?.clearArtistFilter()
        }
        homeMetricsRow.onClearArtistFilter = { [weak self] in
            _ = self?.clearArtistFilter()
        }
        homeChartsPair.heatmap.onRequestAllTime = { [weak self] in
            self?.setRange(.allTime)
        }

        let mainStack = NSStackView(views: [
            homeHeaderView,
            homeMetricsRow,
            homeChartsPair,
            homeRankings,
            breakdownSection
        ])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 18
        mainStack.setCustomSpacing(10, after: homeHeaderView)
        mainStack.setCustomSpacing(18, after: homeMetricsRow)
        mainStack.setCustomSpacing(18, after: homeChartsPair)
        mainStack.setCustomSpacing(14, after: homeRankings)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        scrollDocument.addSubview(mainStack)
        mainStackRef = mainStack
        homeOnlyViews = [homeHeaderView, homeMetricsRow, homeChartsPair]

        dashboardConstraints = [
            scrollView.leadingAnchor.constraint(equalTo: mainAreaContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: mainAreaContainer.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: mainAreaContainer.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: mainAreaContainer.bottomAnchor)
        ]
        NSLayoutConstraint.activate(dashboardConstraints)

        let topConstraint = mainStack.topAnchor.constraint(equalTo: scrollDocument.topAnchor, constant: 14)
        let bottomConstraint = mainStack.bottomAnchor.constraint(equalTo: scrollDocument.bottomAnchor, constant: -16)
        mainStackTopConstraint = topConstraint
        mainStackBottomConstraint = bottomConstraint

        NSLayoutConstraint.activate([
            scrollDocument.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            scrollDocument.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            scrollDocument.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            scrollDocument.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            topConstraint,
            bottomConstraint,
            mainStack.leadingAnchor.constraint(equalTo: scrollDocument.leadingAnchor, constant: 24),
            mainStack.trailingAnchor.constraint(equalTo: scrollDocument.trailingAnchor, constant: -24),

            homeHeaderView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeMetricsRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeChartsPair.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeRankings.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            breakdownSection.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])

        let fillWidth = mainStack.widthAnchor.constraint(equalTo: scrollDocument.widthAnchor, constant: -48)
        fillWidth.priority = .defaultHigh
        fillWidth.isActive = true

        applyHomeOrCalendarChrome()
        updateHomeResponsiveSpacing()
    }

    private func configureCalendarJournalHost(_ host: NSView) {
        pin(calendarJournalView, to: host)
        calendarJournalView.onSelectYear = { [weak self] year in
            guard let self, let period = ListeningPeriod.year(year, in: self.store) else { return }
            self.discardForwardDates()
            self.periodNavigation.clearDrill()
            self.store.selectPeriod(period)
            self.render(self.store.snapshot)
            self.updateCalendarJournal(for: self.store.snapshot)
            self.saveSessionState()
        }
        calendarJournalView.onSelectMonth = { [weak self] year, month in
            self?.drillIntoMonth(year: year, month: month)
        }
        calendarJournalView.onSelectDay = { [weak self] iso in
            _ = self?.selectDay(iso)
        }
        calendarJournalView.onClearDay = { [weak self] in
            _ = self?.clearSelectedDay()
        }
        calendarJournalView.onStepDay = { [weak self] delta in
            _ = self?.stepSelectedDay(delta)
        }
        calendarJournalView.onToggleArtist = { [weak self] artistIndex in
            self?.toggleArtist(index: artistIndex)
        }
        calendarJournalView.onClearArtistFilter = { [weak self] in
            _ = self?.clearArtistFilter()
        }
        calendarJournalView.onOpenDetail = { [weak self] route in
            self?.openMusicDetail(route)
        }
        calendarJournalView.onEscape = { [weak self] in
            _ = self?.handleEscape()
        }
    }

    func makeBreakdownSection() -> NSView {
        let genreColumn = makeGenreColumn()
        let split = BreakdownSplitView(
            genreColumn: genreColumn,
            playlistsColumn: homePlaylistsView
        )
        breakdownSplitView = split
        return split
    }

    func makeGenreColumn() -> NSView {
        let container = NSView()

        let title = NSTextField(labelWithString: "Genres")
        title.font = FontSupport.system(size: 14.5, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        genreSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        genreSubtitleLabel.textColor = Theme.textTertiary
        genreSubtitleLabel.lineBreakMode = .byTruncatingTail
        genreSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [title, genreSubtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        titleStack.translatesAutoresizingMaskIntoConstraints = false

        genreRowsStack.orientation = .vertical
        genreRowsStack.alignment = .width
        genreRowsStack.spacing = 2
        genreRowsStack.translatesAutoresizingMaskIntoConstraints = false

        genreNoteBox.backgroundColorProvider = {
            Theme.surfaceSubtle.withAlphaComponent(0.75)
        }
        genreNoteBox.cornerRadius = 8
        genreNoteBox.isHidden = true
        genreNoteBox.translatesAutoresizingMaskIntoConstraints = false

        genreNoteLabel.font = FontSupport.system(size: 11, weight: .regular)
        genreNoteLabel.textColor = Theme.textSecondary
        genreNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        genreNoteBox.addSubview(genreNoteLabel)

        let genreRowsContainer = NSView()
        genreRowsContainer.translatesAutoresizingMaskIntoConstraints = false
        genreRowsContainer.addSubview(genreRowsStack)
        NSLayoutConstraint.activate([
            genreRowsStack.leadingAnchor.constraint(equalTo: genreRowsContainer.leadingAnchor, constant: -6),
            genreRowsStack.trailingAnchor.constraint(equalTo: genreRowsContainer.trailingAnchor, constant: 6),
            genreRowsStack.topAnchor.constraint(equalTo: genreRowsContainer.topAnchor),
            genreRowsStack.bottomAnchor.constraint(equalTo: genreRowsContainer.bottomAnchor)
        ])

        let detailsStack = NSStackView(views: [genreRowsContainer, genreNoteBox])
        detailsStack.orientation = .vertical
        detailsStack.alignment = .width
        detailsStack.spacing = 10
        detailsStack.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            genreNoteLabel.leadingAnchor.constraint(equalTo: genreNoteBox.leadingAnchor, constant: 10),
            genreNoteLabel.trailingAnchor.constraint(equalTo: genreNoteBox.trailingAnchor, constant: -10),
            genreNoteLabel.topAnchor.constraint(equalTo: genreNoteBox.topAnchor, constant: 8),
            genreNoteLabel.bottomAnchor.constraint(equalTo: genreNoteBox.bottomAnchor, constant: -8)
        ])

        container.addSubview(titleStack)
        container.addSubview(detailsStack)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            titleStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: container.topAnchor),

            detailsStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            detailsStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            detailsStack.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 10),
            detailsStack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])

        return container
    }
}

final class BreakdownSplitView: NSView {
    private let genreColumn: NSView
    private let playlistsColumn: NSView
    private var horizontalConstraints: [NSLayoutConstraint] = []
    private var verticalConstraints: [NSLayoutConstraint] = []
    private var isStacked = false

    init(genreColumn: NSView, playlistsColumn: NSView) {
        self.genreColumn = genreColumn
        self.playlistsColumn = playlistsColumn
        super.init(frame: .zero)
        genreColumn.translatesAutoresizingMaskIntoConstraints = false
        playlistsColumn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(genreColumn)
        addSubview(playlistsColumn)

        horizontalConstraints = [
            genreColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            genreColumn.topAnchor.constraint(equalTo: topAnchor),
            genreColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

            playlistsColumn.leadingAnchor.constraint(equalTo: genreColumn.trailingAnchor, constant: HomeLayout.rankingColumnGutter),
            playlistsColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            playlistsColumn.topAnchor.constraint(equalTo: topAnchor),
            playlistsColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            playlistsColumn.widthAnchor.constraint(equalTo: genreColumn.widthAnchor)
        ]
        verticalConstraints = [
            genreColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            genreColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            genreColumn.topAnchor.constraint(equalTo: topAnchor),

            playlistsColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            playlistsColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            playlistsColumn.topAnchor.constraint(equalTo: genreColumn.bottomAnchor, constant: 24),
            playlistsColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ]
        updateActiveConstraints()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        let shouldStack = bounds.width > 0 && bounds.width < 620
        if shouldStack != isStacked {
            isStacked = shouldStack
            updateActiveConstraints()
        }
        super.layout()
    }

    private func updateActiveConstraints() {
        NSLayoutConstraint.deactivate(horizontalConstraints)
        NSLayoutConstraint.deactivate(verticalConstraints)
        NSLayoutConstraint.activate(isStacked ? verticalConstraints : horizontalConstraints)
    }
}
