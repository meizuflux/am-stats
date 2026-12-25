import AppKit
import QuartzCore

extension DashboardWindowController {
    // MARK: - Error UI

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
        barChartView.suspendHover = true
        donutChartView.suspendHover = true
        homeChartsPair.activityChart.suspendHover = true
        homeChartsPair.heatmap.suspendHover = true
        homeChartsPair.activityChart.clearHover()
        homeChartsPair.heatmap.clearHover()
        homeMetricsRow.suspendHover = true
        homeMetricsRow.clearHover()
        homeRankings.clearHover()
        for row in genreRowViews {
            row.suspendHover = true
            row.setHighlighted(false)
        }
        barChartView.setHoveredIndex(nil)
        donutChartView.setHoveredGenre(nil, notify: true)
    }

    @objc func endScrolling() {
        barChartView.suspendHover = false
        donutChartView.suspendHover = false
        homeChartsPair.activityChart.suspendHover = false
        homeChartsPair.heatmap.suspendHover = false
        homeMetricsRow.suspendHover = false
        for row in genreRowViews { row.suspendHover = false }
    }

    // MARK: - Editorial Shell Construction

    func buildDashboardUI() {
        guard let content = window?.contentView else { return }

        let topBar = UnifiedTopBarView(
            backButton: navigation.backButton,
            forwardButton: navigation.forwardButton,
            collapseButton: navigation.collapseButton
        )
        populateTopBarDateMenu(topBar.dateButton)
        topBar.onFilterButtonPressed = { [weak self] anchor in
            self?.presentTopBarFilterMenu(from: anchor)
        }
        topBar.onSearchSubmit = { [weak self] query in
            self?.openSongs(with: MusicSongsAction(songID: nil, query: query))
        }
        if let window {
            topBar.attach(to: window)
        }
        content.addSubview(topBar.backdropView)
        unifiedTopBar = topBar

        navigation.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(navigation)
        (window as? DashboardWindow)?.sidebarNavigation = navigation
        (window as? DashboardWindow)?.dashboardBarChartView = barChartView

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
                // Entering a period context from Overview (Years / Eras) keeps
                // Overview's own range + artist filter saved for when we return.
                self.captureOverviewContextIfNeeded()
                if self.navigation.currentSection == .eras,
                   let existing = self.erasView,
                   let selectedIndex = existing.selectedIndex,
                   existing.report.eras.indices.contains(selectedIndex),
                   let selectedPeriod = self.makeEraPeriod(for: existing.report.eras[selectedIndex]) {
                    // Revisiting the cached Eras view keeps its selected era.
                    self.store.selectPeriod(selectedPeriod)
                } else {
                    self.store.selectPeriod(period)
                }
            } else {
                self.restoreOverviewContext()
            }
            self.render(self.store.snapshot)
            self.saveSessionState()
            self.scrollDocument.scroll(.zero)
        }
        navigation.onArtist = { [weak self] index in
            guard let self else { return }
            if self.store.selectedArtistIndex != index { self.toggleArtist(index: index) }
            self.scrollDocument.scroll(.zero)
        }
        navigation.onSection = { [weak self] section in
            self?.show(section: section)
        }
        navigation.onSettings = { [weak self] in
            self?.openSettingsFromSidebar()
        }
        navigation.onSidebarCollapsedChanged = { [weak self] _ in
            self?.saveSessionState()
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

        // Top utility bar for dashboard sections
        buildUtilityBar()
        utilityBar.translatesAutoresizingMaskIntoConstraints = false
        mainAreaContainer.addSubview(utilityBar)

        // Single Overview scroll surface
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

        // Secondary section hosts fill the full detail container (no dashboard utility bar).
        let erasHost = NSView()
        let insightsHost = NSView()
        let replayHost = LayerSurfaceView()
        replayHost.backgroundColorProvider = { InsightPalette.ink }
        let statisticsHost = NSView()
        let songsHost = NSView()
        let discoveryHost = NSView()
        let libraryHost = NSView()
        let artistsHost = NSView()
        let albumsHost = NSView()
        for host in [erasHost, insightsHost, replayHost, statisticsHost, songsHost, discoveryHost, libraryHost, artistsHost, albumsHost] {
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
        self.erasHost = erasHost
        self.insightsHost = insightsHost
        self.replayHost = replayHost
        self.statisticsHost = statisticsHost
        self.songsHost = songsHost
        self.discoveryHost = discoveryHost
        self.libraryHost = libraryHost
        self.artistsHost = artistsHost
        self.albumsHost = albumsHost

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
        NSLayoutConstraint.activate([
            musicDetailHost.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            musicDetailHost.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            musicDetailHost.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
            musicDetailHost.widthAnchor.constraint(equalToConstant: Self.musicInspectorWidth),

            musicDetailDivider.trailingAnchor.constraint(equalTo: musicDetailHost.leadingAnchor),
            musicDetailDivider.topAnchor.constraint(equalTo: musicDetailHost.topAnchor),
            musicDetailDivider.bottomAnchor.constraint(equalTo: musicDetailHost.bottomAnchor)
        ])
        musicDetailCoordinator.attach(hostView: musicDetailHost, covers: covers)

        // Overview vertical document flow (borderless, editorial rhythm)
        scrollDocument.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = scrollDocument

        let heroBand = makeHeroBand()
        let chartSection = makeChartSection()
        dayDetailView.isHidden = true
        dayDetailView.covers = covers
        dayDetailView.onClose = { [weak self] in
            self?.clearSelectedDay()
        }
        dayDetailView.onStepDay = { [weak self] delta in
            self?.stepSelectedDay(delta)
        }
        dayDetailView.onToggleArtist = { [weak self] artistIndex in
            self?.toggleArtist(index: artistIndex)
        }
        dayDetailView.onOpenDetail = { [weak self] route in
            self?.openMusicDetail(route)
        }
        let sectionDivider = HairlineView(axis: .horizontal, color: Theme.hairline)
        homeRankings.onOpen = { [weak self] route in self?.openMusicDetail(route) }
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
        homeMetricsRow.onOpenPlays = { [weak self] in
            guard let self else { return }
            if self.homeStatsArchive != nil {
                self.navigation.select(.statistics)
            } else {
                self.navigation.select(.songs)
            }
        }
        homeMetricsRow.onOpenArtists = { [weak self] in
            self?.navigation.select(.artists)
        }
        homeMetricsRow.onOpenSongs = { [weak self] in
            self?.navigation.select(.songs)
        }
        homeHeaderView.onClearArtistFilter = { [weak self] in
            _ = self?.clearArtistFilter()
        }
        homeMetricsRow.onClearArtistFilter = { [weak self] in
            _ = self?.clearArtistFilter()
        }
        homeChartsPair.activityChart.onSelectBucket = { [weak self] bucket in
            self?.openCalendar(for: bucket)
        }
        homeChartsPair.activityChart.onOpenCalendar = { [weak self] in
            self?.browseCalendar()
        }
        homeChartsPair.heatmap.onRequestAllTime = { [weak self] in
            self?.setRange(.allTime)
        }
        let topographySection = makeTopographySection()

        yearCalendarView.onSelectMonth = { [weak self] year, month in
            self?.drillIntoMonth(year: year, month: month)
        }
        yearCalendarView.onSelectDay = { [weak self] iso, year, month in
            guard let self else { return }
            self.drillIntoMonth(year: year, month: month, selectDayISO: iso)
        }
        yearCalendarView.onEscape = { [weak self] in
            guard let self else { return }
            _ = self.handleEscape()
        }

        let mainStack = NSStackView(views: [
            navigation.previews,
            navigation.insight,
            homeHeaderView,
            homeMetricsRow,
            homeChartsPair,
            heroBand,
            chartSection,
            dayDetailView,
            yearCalendarView,
            sectionDivider,
            homeRankings,
            breakdownSection,
            homeRhythm,
            topographySection
        ])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 18
        mainStack.setCustomSpacing(14, after: navigation.previews)
        mainStack.setCustomSpacing(12, after: navigation.insight)
        mainStack.setCustomSpacing(10, after: homeHeaderView)
        mainStack.setCustomSpacing(18, after: homeMetricsRow)
        mainStack.setCustomSpacing(18, after: homeChartsPair)
        mainStack.setCustomSpacing(24, after: heroBand)
        mainStack.setCustomSpacing(14, after: chartSection)
        mainStack.setCustomSpacing(20, after: dayDetailView)
        mainStack.setCustomSpacing(20, after: sectionDivider)
        mainStack.setCustomSpacing(14, after: homeRankings)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        scrollDocument.addSubview(mainStack)
        mainStackRef = mainStack
        homeOnlyViews = [homeHeaderView, homeMetricsRow, homeChartsPair]
        calendarOnlyViews = [heroBand, chartSection, sectionDivider, homeRhythm]

        let barHeight = utilityBar.heightAnchor.constraint(equalToConstant: 0)
        utilityBarHeightConstraint = barHeight
        utilityBar.isHidden = true

        dashboardConstraints = [
            utilityBar.leadingAnchor.constraint(equalTo: mainAreaContainer.leadingAnchor),
            utilityBar.trailingAnchor.constraint(equalTo: mainAreaContainer.trailingAnchor),
            utilityBar.topAnchor.constraint(equalTo: mainAreaContainer.topAnchor),
            barHeight,

            scrollView.leadingAnchor.constraint(equalTo: mainAreaContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: mainAreaContainer.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: utilityBar.bottomAnchor),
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

            navigation.previews.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            navigation.insight.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeHeaderView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeMetricsRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeChartsPair.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            heroBand.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            chartSection.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            dayDetailView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            yearCalendarView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            sectionDivider.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeRhythm.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            homeRankings.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            breakdownSection.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            topographySection.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])

        barChartView.onSelectBucket = { [weak self] index in
            guard let self else { return }
            let s = self.store.snapshot
            guard let index, s.chartBuckets.indices.contains(index) else {
                self.selectedDayISO = nil
                self.updateDayDetail(for: s)
                self.updateResetControlState()
                return
            }
            let bucket = s.chartBuckets[index]
            switch s.chartGranularity {
            case .day:
                self.discardForwardDates()
                self.selectedDayISO = bucket.key
                self.updateDayDetail(for: s)
                self.updateYearCalendar(for: s)
                self.updateResetControlState()
            case .month:
                if let start = CivilDate.parseISO(bucket.isoStart) {
                    self.drillIntoMonth(year: start.year, month: start.month)
                }
            case .year:
                if let start = CivilDate.parseISO(bucket.isoStart) {
                    self.drillIntoYear(start.year)
                }
            }
        }

        let fillWidth = mainStack.widthAnchor.constraint(equalTo: scrollDocument.widthAnchor, constant: -48)
        fillWidth.priority = .defaultHigh
        fillWidth.isActive = true

        applyHomeOrCalendarChrome()
        updateHomeResponsiveSpacing()

        donutChartView.onHoverGenreChanged = { [weak self] key in
            guard let self else { return }
            for row in self.genreRowViews {
                row.setHighlighted(key != nil && row.genreKey == key)
            }
        }
    }

    func buildUtilityBar() {
        utilityBar.backgroundColorProvider = { Theme.canvas }

        spanLabel.font = FontSupport.system(size: 12.5, weight: .medium)
        spanLabel.textColor = Theme.textSecondary
        spanLabel.lineBreakMode = .byTruncatingTail
        spanLabel.setContentCompressionResistancePriority(.init(49), for: .horizontal)

        subtitleTail.font = FontSupport.system(size: 12, weight: .regular)
        subtitleTail.textColor = Theme.textTertiary
        subtitleTail.lineBreakMode = .byTruncatingTail
        subtitleTail.setContentCompressionResistancePriority(.init(48), for: .horizontal)

        filterChip.target = self
        filterChip.action = #selector(clearArtistAction(_:))
        filterChip.isHidden = true
        filterChip.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        filterChip.setContentCompressionResistancePriority(.init(47), for: .horizontal)
        filterChip.cell?.lineBreakMode = .byTruncatingTail

        let leftStack = NSStackView(views: [spanLabel, subtitleTail, filterChip])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 8
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        rangeControl.target = self
        rangeControl.action = #selector(rangeSegmentChanged(_:))
        rangeControl.selectedSegment = 1
        rangeControl.setAccessibilityLabel("Time range")
        rangeControl.setAccessibilityHelp("Select a preset range with ⌘1–⌘4, or choose a custom number of days.")
        rangeControl.toolTip = "Time range (⌘1–⌘4) · Custom days"
        rangeControl.translatesAutoresizingMaskIntoConstraints = false
        rangeControl.heightAnchor.constraint(equalToConstant: UtilityRangeControl.controlHeight).isActive = true

        resetButton.target = self
        resetButton.action = #selector(resetAction(_:))
        resetButton.setAccessibilityLabel("Reset view")
        resetButton.toolTip = "Reset to 30 days and all artists (⌘0)"
        resetButton.translatesAutoresizingMaskIntoConstraints = false

        dateMenu.controlSize = .regular
        dateMenu.isBordered = false
        dateMenu.font = FontSupport.system(size: 12, weight: .medium)
        dateMenu.contentTintColor = Theme.textPrimary
        dateMenu.imagePosition = .imageLeading
        dateMenu.addItem(withTitle: "All Time")
        if let calendarSymbol = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .medium)) {
            calendarSymbol.isTemplate = true
            dateMenu.item(at: 0)?.image = calendarSymbol
        }
        dateMenu.setAccessibilityLabel("Listening period")
        dateMenu.toolTip = "Choose a year, rolling range, or calendar"
        let all = NSMenuItem(title: "All Time", action: #selector(chooseDateRange(_:)), keyEquivalent: "")
        all.target = self
        all.tag = TimeRange.allTime.rawValue
        dateMenu.menu?.addItem(all)
        for period in ListeningPeriod.years(in: store).reversed() {
            let item = NSMenuItem(title: period.title, action: #selector(chooseHomeYear(_:)), keyEquivalent: "")
            item.representedObject = period
            item.target = self
            item.tag = period.startYear
            dateMenu.menu?.addItem(item)
        }
        dateMenu.menu?.addItem(.separator())
        for range in [TimeRange.days7, .days30, .days90, .custom] {
            let title = range == .custom ? "Custom Days…" : "Last " + range.label
            let item = NSMenuItem(title: title, action: #selector(chooseDateRange(_:)), keyEquivalent: "")
            item.tag = range.rawValue
            item.target = self
            dateMenu.menu?.addItem(item)
        }
        dateMenu.menu?.addItem(.separator())
        let calendar = NSMenuItem(title: "Browse Calendar…", action: #selector(browseCalendar), keyEquivalent: "")
        calendar.target = self
        calendar.tag = -1
        dateMenu.menu?.addItem(calendar)
        let rangeStack = NSStackView(views: [rangeControl, dateMenu, resetButton])
        rangeStack.orientation = .horizontal
        rangeStack.alignment = .centerY
        rangeStack.spacing = 4
        rangeStack.translatesAutoresizingMaskIntoConstraints = false

        rangeControlGroup.translatesAutoresizingMaskIntoConstraints = false
        rangeControlGroup.addSubview(rangeStack)
        NSLayoutConstraint.activate([
            rangeStack.leadingAnchor.constraint(equalTo: rangeControlGroup.leadingAnchor, constant: 6),
            rangeStack.trailingAnchor.constraint(equalTo: rangeControlGroup.trailingAnchor, constant: -6),
            rangeStack.centerYAnchor.constraint(equalTo: rangeControlGroup.centerYAnchor),
            rangeStack.topAnchor.constraint(greaterThanOrEqualTo: rangeControlGroup.topAnchor, constant: 2),
            rangeStack.bottomAnchor.constraint(lessThanOrEqualTo: rangeControlGroup.bottomAnchor, constant: -2),
            rangeControlGroup.heightAnchor.constraint(equalToConstant: 30)
        ])

        let artistField = navigation.artist
        artistField.controlSize = .small
        artistField.font = FontSupport.system(size: 11.5, weight: .regular)
        artistField.delegate = self
        artistField.translatesAutoresizingMaskIntoConstraints = false
        let preferredWidth = artistField.widthAnchor.constraint(equalToConstant: 170)
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true
        artistField.widthAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true
        artistField.heightAnchor.constraint(equalToConstant: 30).isActive = true
        artistField.toolTip = "Find artist in this period (⌘F)"
        artistField.setAccessibilityHelp("Type to find an artist. Return selects a match, Escape clears the filter. (⌘F)")
        navigation.onClearArtist = { [weak self] in
            _ = self?.clearArtistFilter()
        }

        let rightStack = NSStackView(views: [artistField, rangeControlGroup])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let bottomLine = HairlineView(axis: .horizontal, color: Theme.hairline)

        utilityBar.addSubview(leftStack)
        utilityBar.addSubview(rightStack)
        utilityBar.addSubview(bottomLine)

        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: utilityBar.leadingAnchor, constant: 28),
            leftStack.centerYAnchor.constraint(equalTo: utilityBar.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -12),

            rightStack.trailingAnchor.constraint(equalTo: utilityBar.trailingAnchor, constant: -28),
            rightStack.centerYAnchor.constraint(equalTo: utilityBar.centerYAnchor),

            bottomLine.leadingAnchor.constraint(equalTo: utilityBar.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: utilityBar.trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: utilityBar.bottomAnchor)
        ])
    }

    func makeHeroBand() -> NSView {
        let band = HeroBandView(
            heroTotal: heroTotal,
            metricArtists: metricArtists,
            metricAverage: metricAverage,
            metricPeak: metricPeak
        )
        heroBandView = band
        return band
    }

    func makeChartSection() -> NSView {
        let section = NSView()

        chartTitleLabel.font = FontSupport.system(size: 14, weight: .semibold)
        chartTitleLabel.textColor = Theme.textPrimary
        chartTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chartSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        chartSubtitleLabel.textColor = Theme.textTertiary
        chartSubtitleLabel.lineBreakMode = .byTruncatingTail
        chartSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        periodBackButton.activeStyle = false
        periodBackButton.target = self
        periodBackButton.action = #selector(periodBackAction(_:))
        periodBackButton.setAccessibilityLabel("Back to all years")
        periodBackButton.isHidden = true

        let titleRow = NSStackView(views: [periodBackButton, chartTitleLabel, chartSubtitleLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 10

        avgLegendLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
        avgLegendLabel.textColor = Theme.textTertiary
        avgLegendLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let avgLegend = NSStackView(views: [LegendSwatchView(style: .dashedLine), avgLegendLabel])
        avgLegend.orientation = .horizontal
        avgLegend.alignment = .centerY
        avgLegend.spacing = 6

        let headerRow = NSView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        avgLegend.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(titleRow)
        headerRow.addSubview(avgLegend)

        NSLayoutConstraint.activate([
            titleRow.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            titleRow.topAnchor.constraint(equalTo: headerRow.topAnchor),
            titleRow.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),

            avgLegend.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            avgLegend.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            avgLegend.leadingAnchor.constraint(greaterThanOrEqualTo: titleRow.trailingAnchor, constant: 12)
        ])

        barChartView.translatesAutoresizingMaskIntoConstraints = false
        barChartView.heightAnchor.constraint(equalToConstant: 214).isActive = true

        headerRow.translatesAutoresizingMaskIntoConstraints = false
        section.addSubview(headerRow)
        section.addSubview(barChartView)

        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: section.leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: section.trailingAnchor),
            headerRow.topAnchor.constraint(equalTo: section.topAnchor),

            barChartView.leadingAnchor.constraint(equalTo: section.leadingAnchor, constant: -6),
            barChartView.trailingAnchor.constraint(equalTo: section.trailingAnchor, constant: 4),
            barChartView.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            barChartView.bottomAnchor.constraint(equalTo: section.bottomAnchor)
        ])

        return section
    }

    func makeBreakdownSection() -> NSView {
        let artistsColumn = makeRankedArtistsColumn()
        let genreColumn = makeGenreColumn()
        let verticalRule = HairlineView(axis: .vertical, color: Theme.hairline)
        let split = BreakdownSplitView(artistsColumn: artistsColumn, verticalRule: verticalRule, genreColumn: genreColumn)
        breakdownSplitView = split
        return split
    }

    func makeRankedArtistsColumn() -> NSView {
        let container = NSView()

        let title = NSTextField(labelWithString: "Top artists")
        title.font = FontSupport.system(size: 14, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.setContentHuggingPriority(.required, for: .horizontal)

        artistsSubtitleLabel.font = FontSupport.system(size: 11.5, weight: .regular)
        artistsSubtitleLabel.textColor = Theme.textTertiary
        artistsSubtitleLabel.lineBreakMode = .byTruncatingTail
        artistsSubtitleLabel.maximumNumberOfLines = 1
        artistsSubtitleLabel.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        artistsSubtitleLabel.setContentHuggingPriority(.init(100), for: .horizontal)

        let titleStack = NSStackView(views: [title, artistsSubtitleLabel])
        titleStack.orientation = .horizontal
        titleStack.alignment = .firstBaseline
        titleStack.spacing = 8

        showAllButton.activeStyle = true
        showAllButton.target = self
        showAllButton.action = #selector(clearArtistAction(_:))
        showAllButton.isHidden = true

        let header = NSView()
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        showAllButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleStack)
        header.addSubview(showAllButton)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: header.topAnchor),
            titleStack.bottomAnchor.constraint(equalTo: header.bottomAnchor),

            showAllButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            showAllButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            showAllButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleStack.trailingAnchor, constant: 10)
        ])

        artistsListStack.orientation = .vertical
        artistsListStack.alignment = .width
        artistsListStack.spacing = 0
        artistsListStack.translatesAutoresizingMaskIntoConstraints = false

        unassignedNoteLabel.font = FontSupport.system(size: 10.5, weight: .regular)
        unassignedNoteLabel.textColor = Theme.textTertiary
        unassignedNoteLabel.lineBreakMode = .byWordWrapping
        unassignedNoteLabel.maximumNumberOfLines = 0
        unassignedNoteLabel.setContentCompressionResistancePriority(.init(48), for: .horizontal)

        let unassignedDivider = HairlineView(axis: .horizontal, color: Theme.borderSubtle)
        unassignedSection.orientation = .vertical
        unassignedSection.alignment = .width
        unassignedSection.spacing = 4
        unassignedSection.translatesAutoresizingMaskIntoConstraints = false
        unassignedSection.addArrangedSubview(unassignedDivider)
        unassignedSection.addArrangedSubview(unassignedRow)
        unassignedSection.addArrangedSubview(unassignedNoteLabel)
        unassignedSection.isHidden = true

        let bodyStack = NSStackView(views: [artistsListStack, unassignedSection])
        bodyStack.orientation = .vertical
        bodyStack.alignment = .width
        bodyStack.spacing = 10
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        header.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header)
        container.addSubview(bodyStack)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            header.topAnchor.constraint(equalTo: container.topAnchor),

            bodyStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: -6),
            bodyStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: 6),
            bodyStack.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            bodyStack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])

        return container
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

        donutChartView.translatesAutoresizingMaskIntoConstraints = false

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

        let detailsStack = NSStackView(views: [genreRowsStack, genreNoteBox])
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

        let contentView = GenreBreakdownContentView(donut: donutChartView, details: detailsStack)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        genreContentView = contentView

        container.addSubview(titleStack)
        container.addSubview(contentView)

        NSLayoutConstraint.activate([
            titleStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            titleStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            titleStack.topAnchor.constraint(equalTo: container.topAnchor),

            contentView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 10),
            contentView.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor)
        ])

        return container
    }

    func makeTopographySection() -> NSView {
        topographyView.translatesAutoresizingMaskIntoConstraints = false
        weeklyRhythmView.translatesAutoresizingMaskIntoConstraints = false
        environmentView.translatesAutoresizingMaskIntoConstraints = false

        let disclosure = NSButton(title: "", target: self,
                                  action: #selector(toggleListeningPatterns(_:)))
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.state = .off
        disclosure.setAccessibilityLabel("Listening patterns across all history")
        let label = NSButton(title: "Listening patterns · All history", target: disclosure,
                             action: #selector(NSButton.performClick(_:)))
        label.isBordered = false
        label.font = FontSupport.system(size: 15, weight: .semibold)
        label.refusesFirstResponder = true
        label.setAccessibilityElement(false)
        let header = NSStackView(views: [disclosure, label])
        header.spacing = 6
        topographySection.orientation = .vertical
        topographySection.alignment = .leading
        topographySection.spacing = 14
        topographySection.addArrangedSubview(header)
        for card in [topographyView, weeklyRhythmView, environmentView] as [NSView] {
            card.isHidden = true
            topographySection.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: topographySection.widthAnchor).isActive = true
        }
        topographySection.isHidden = true
        topographySection.translatesAutoresizingMaskIntoConstraints = false

        return topographySection
    }

    @objc func toggleListeningPatterns(_ sender: NSButton) {
        let collapsed = sender.state != .on
        for card in [topographyView, weeklyRhythmView, environmentView] as [NSView] {
            card.isHidden = collapsed
        }
    }
}

final class GenreBreakdownContentView: NSView {
    private let donut: NSView
    private let details: NSView
    private var wideConstraints: [NSLayoutConstraint] = []
    private var stackedConstraints: [NSLayoutConstraint] = []
    private var isWide = false

    var prefersWideLayout = false {
        didSet {
            if oldValue != prefersWideLayout { updateLayoutMode() }
        }
    }

    init(donut: NSView, details: NSView) {
        self.donut = donut
        self.details = details
        super.init(frame: .zero)
        donut.translatesAutoresizingMaskIntoConstraints = false
        details.translatesAutoresizingMaskIntoConstraints = false
        addSubview(donut)
        addSubview(details)

        wideConstraints = [
            donut.leadingAnchor.constraint(equalTo: leadingAnchor),
            donut.centerYAnchor.constraint(equalTo: centerYAnchor),
            donut.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            donut.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            donut.widthAnchor.constraint(equalToConstant: HomeLayout.genreDonutSize.width),
            donut.heightAnchor.constraint(equalToConstant: HomeLayout.genreDonutSize.height),

            details.leadingAnchor.constraint(equalTo: donut.trailingAnchor, constant: 32),
            details.trailingAnchor.constraint(equalTo: trailingAnchor),
            details.topAnchor.constraint(equalTo: topAnchor),
            details.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ]

        stackedConstraints = [
            donut.leadingAnchor.constraint(equalTo: leadingAnchor),
            donut.trailingAnchor.constraint(equalTo: trailingAnchor),
            donut.topAnchor.constraint(equalTo: topAnchor),
            donut.heightAnchor.constraint(equalToConstant: 158),

            details.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -6),
            details.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 6),
            details.topAnchor.constraint(equalTo: donut.bottomAnchor, constant: 10),
            details.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ]

        NSLayoutConstraint.activate(stackedConstraints)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        updateLayoutMode()
    }

    private func updateLayoutMode() {
        let shouldWide = prefersWideLayout && (bounds.width == 0 || bounds.width >= HomeLayout.genreWideThreshold)
        guard shouldWide != isWide else { return }
        isWide = shouldWide
        NSLayoutConstraint.deactivate(shouldWide ? stackedConstraints : wideConstraints)
        NSLayoutConstraint.activate(shouldWide ? wideConstraints : stackedConstraints)
    }
}

final class BreakdownSplitView: NSView {
    private let artistsColumn: NSView
    private let verticalRule: NSView
    private let genreColumn: NSView
    private var horizontalConstraints: [NSLayoutConstraint] = []
    private var verticalConstraints: [NSLayoutConstraint] = []
    private var genresOnlyConstraints: [NSLayoutConstraint] = []
    private var isStacked = false

    var genresOnly = false {
        didSet {
            if oldValue != genresOnly { updateActiveConstraints() }
        }
    }

    init(artistsColumn: NSView, verticalRule: NSView, genreColumn: NSView) {
        self.artistsColumn = artistsColumn
        self.verticalRule = verticalRule
        self.genreColumn = genreColumn
        super.init(frame: .zero)
        artistsColumn.translatesAutoresizingMaskIntoConstraints = false
        verticalRule.translatesAutoresizingMaskIntoConstraints = false
        genreColumn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(artistsColumn)
        addSubview(verticalRule)
        addSubview(genreColumn)

        horizontalConstraints = [
            artistsColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            artistsColumn.topAnchor.constraint(equalTo: topAnchor),
            artistsColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

            verticalRule.leadingAnchor.constraint(equalTo: artistsColumn.trailingAnchor, constant: 24),
            verticalRule.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            verticalRule.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),

            genreColumn.leadingAnchor.constraint(equalTo: verticalRule.trailingAnchor, constant: 24),
            genreColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            genreColumn.topAnchor.constraint(equalTo: topAnchor),
            genreColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),

            genreColumn.widthAnchor.constraint(greaterThanOrEqualToConstant: 248),
            genreColumn.widthAnchor.constraint(lessThanOrEqualToConstant: 330),
            genreColumn.widthAnchor.constraint(equalTo: artistsColumn.widthAnchor, multiplier: 0.56).withPriority(.defaultLow)
        ]
        verticalConstraints = [
            artistsColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            artistsColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            artistsColumn.topAnchor.constraint(equalTo: topAnchor),

            genreColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            genreColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            genreColumn.topAnchor.constraint(equalTo: artistsColumn.bottomAnchor, constant: 24),
            genreColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ]
        genresOnlyConstraints = [
            genreColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
            genreColumn.trailingAnchor.constraint(equalTo: trailingAnchor),
            genreColumn.topAnchor.constraint(equalTo: topAnchor),
            genreColumn.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ]
        NSLayoutConstraint.activate(horizontalConstraints)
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
        NSLayoutConstraint.deactivate(genresOnlyConstraints)
        if genresOnly {
            artistsColumn.isHidden = true
            verticalRule.isHidden = true
            NSLayoutConstraint.activate(genresOnlyConstraints)
        } else {
            artistsColumn.isHidden = false
            verticalRule.isHidden = isStacked
            NSLayoutConstraint.activate(isStacked ? verticalConstraints : horizontalConstraints)
        }
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
