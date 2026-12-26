import AppKit
import QuartzCore

extension DashboardWindowController {
    // MARK: - State Rendering

    func updateResetControlState() {
        updateHistoryButtons()
        let available = isResetAvailable
        if resetButton.isHidden != !available { resetButton.isHidden = !available }
        if resetButton.isEnabled != available { resetButton.isEnabled = available }
        if resetButton.activeStyle != available { resetButton.activeStyle = available }
        let defaultLabel = homeYear?.title ?? "All Time"
        resetButton.toolTip = available
            ? "Reset to \(defaultLabel) and all artists (⌘0)"
            : "Already at \(defaultLabel) and all artists"
        resetButton.setAccessibilityHelp(available
            ? "Reset the time range, artist filter, and selected day to \(defaultLabel)."
            : "Nothing to reset. Already showing \(defaultLabel), all artists, with no day selected.")
        resetButton.setAccessibilityValue(available ? "Available" : "Unavailable")
        resetMenuItem?.isEnabled = available
    }

    func render(_ s: DashboardSnapshot) {
        navigation.update(s)
        let calendarScope = store.period?.kind == .year || (store.period == nil && s.range == .allTime)
        dateMenu.isHidden = currentSection != .overview || homeYear == nil
        if !dateMenu.isHidden {
            let title = calendarScope ? (store.period?.title ?? "All Time") : (store.period?.title ?? "Years")
            dateMenu.item(at: 0)?.title = title
            dateMenu.setAccessibilityValue(title)
            for item in dateMenu.itemArray.dropFirst() where !item.isSeparatorItem {
                item.state = item.tag == (store.period?.startYear ?? s.range.rawValue) ? .on : .off
            }
        }
        rangeControl.isHidden = store.period != nil || (calendarScope && !dateMenu.isHidden)

        let activePeriodForTitle = effectiveHomePeriod(for: s)
        let topDateTitle: String
        if let period = activePeriodForTitle {
            topDateTitle = period.title
        } else if s.range == .allTime {
            topDateTitle = "All Time"
        } else {
            topDateTitle = s.dateSpanLabel
        }
        unifiedTopBar?.updateDate(title: topDateTitle, activeTag: activePeriodForTitle?.startYear ?? s.range.rawValue)

        // Utility strip context
        let spanText: String
        let subtitleText: String
        if let period = store.period {
            switch period.kind {
            case .year:
                spanText = period.span
            case .month:
                spanText = "\(period.title) · \(period.span)"
            case .era:
                spanText = "\(period.title) · \(period.span)"
            }
            subtitleText = period.note
        } else {
            spanText = s.dateSpanLabel
            subtitleText = s.selectedArtist == nil ? "Play Activity" : ""
        }
        if spanLabel.stringValue != spanText {
            spanLabel.stringValue = spanText
            spanLabel.toolTip = spanText
        }
        if subtitleTail.stringValue != subtitleText {
            subtitleTail.stringValue = subtitleText
            subtitleTail.toolTip = subtitleText
        }

        if let artist = s.selectedArtist {
            subtitleTail.isHidden = true
            filterChip.setArtist(artist)
            let compactBar = utilityBar.bounds.width > 0 && utilityBar.bounds.width < 660
            filterChip.isHidden = compactBar && !navigation.artist.isHidden
        } else {
            subtitleTail.isHidden = subtitleTail.stringValue.isEmpty || currentSection == .overview
            filterChip.isHidden = true
        }

        syncRangeControl(s)
        updateResetControlState()
        rangeControlGroup.isHidden = dateMenu.isHidden && rangeControl.isHidden && resetButton.isHidden

        let isHome = currentSection == .overview
        if isHome {
            calendarNeedsRefresh = true
        } else if currentSection == .years {
            calendarNeedsRefresh = false
            updateCalendarJournal(for: s)
        }
        updateResetControlState()
        musicDetailCoordinator.syncOriginScope(currentMusicDetailScope())

        // Only calendar periods can be ranked from the monthly song archive.
        let effectivePeriod = effectiveHomePeriod(for: s)
        let scope = currentHomeSongScope(for: s, effectivePeriod: effectivePeriod)
        let context = isHome ? HomeDatabaseRequest.make(
            store: store, snapshot: s, effectivePeriod: effectivePeriod, sourcePath: store.sourcePath
        ) : nil
        let databaseState = homeDatabaseCoordinator.resolve(context) { [weak self] state in
            guard let self, let context, self.currentSection == .overview,
                  self.homeDatabaseCoordinator.request == context,
                  context.matches(self.store.snapshot, sourcePath: self.store.sourcePath) else { return }
            self.applyHomeDatabaseState(state, snapshot: self.store.snapshot, scope: scope)
        }
        applyHomeOrCalendarChrome()
        updateHomeResponsiveSpacing()
        updateHomeMetrics(for: s, scope: scope, database: databaseState, request: context)
        // Start at the snapshot bounds, including sparse leading buckets.
        // A subsequent user trim survives a refresh of the same selection.
        if isHome, homeChartsPair.trimLeadingSparse,
           homeChartsPair.activityChart.series.buckets.isEmpty {
            homeChartsPair.toggleTrimLeadingSparse()
        }
        homeChartsPair.update(
            snapshot: s,
            period: effectivePeriod,
            selectedDayISO: selectedDayISO,
            database: databaseState
        )
        homeRankings.recoveryActionTitle = homeYear.map { "Switch to \($0.title)" } ?? "Switch to All Time"
        homeRankings.configure(scope: scope, snapshot: s, catalog: artworkCatalog, covers: covers, alwaysShow: isHome)
        homeRankings.applyDatabase(databaseState)
        homePlaylistsView.apply(databaseState, loading: homeDatabaseCoordinator.isLoading, covers: covers)
        breakdownSection.isHidden = false

        updateGenreBreakdown(for: s, genres: isHome ? databaseState?.genres : nil,
                             partial: databaseState?.coveragePolicy.activity.current == .partial)
        captureOverviewContextIfNeeded()
    }

    func updateGenreBreakdown(for s: DashboardSnapshot, genres: HomeGenreBreakdown?, partial: Bool = false) {
        let total = genres?.totalMilliseconds ?? s.totalMilliseconds
        let otherCount = genres?.otherMemberCount ?? s.otherGenreMemberCount
        // Genre Breakdown (normalize aliases BEFORE computing subtitle count so totals always reconcile!)
        let displayedGenres = HomeMetricsBuilder.normalizedGenreBreakdown(genres?.items ?? s.genreBreakdown, totalMilliseconds: total)
        let namedGenreCount = displayedGenres.filter { !$0.isOther }.count
        let reconciledGenreTotal = namedGenreCount + otherCount
        let genreSubtitle: String
        if let selected = s.selectedArtist {
            genreSubtitle = otherCount > 0
                ? "Filtered to \(selected) · \(otherCount) in Other"
                : "Filtered to \(selected)"
        } else if otherCount > 0 && reconciledGenreTotal > namedGenreCount {
            genreSubtitle = "Top \(namedGenreCount) of \(reconciledGenreTotal) · \(otherCount) in Other"
        } else {
            genreSubtitle = "Share of recorded time"
        }
        let subtitle = partial ? genreSubtitle + " · Partial coverage" : genreSubtitle
        if genreSubtitleLabel.stringValue != subtitle { genreSubtitleLabel.stringValue = subtitle }
        donutChartView.update(genres: displayedGenres, totalMilliseconds: total)

        while genreRowViews.count < displayedGenres.count {
            let row = GenreRowView()
            row.onHoverChanged = { [weak self] key in
                self?.donutChartView.setHoveredGenre(key, notify: false)
            }
            row.onSelectGenre = { [weak self, weak row] genre in
                guard let self, let row, !genre.isOther, !genre.isUnknown else { return }
                self.presentGenreArtistsPopover(for: genre, from: row)
            }
            genreRowsStack.addArrangedSubview(row)
            genreRowViews.append(row)
        }
        let hoveredKey = donutChartView.hoveredGenreKey
        for (i, row) in genreRowViews.enumerated() {
            if i < displayedGenres.count {
                let genre = displayedGenres[i]
                row.isHidden = false
                row.configure(genre: genre)
                row.setHighlighted(hoveredKey != nil && row.genreKey == hoveredKey)
            } else {
                row.isHidden = true
            }
        }

        if let artist = s.selectedArtist, let primary = displayedGenres.first, !primary.isOther {
            let subject = s.selectedArtistIsUnknown ? "Unassigned time" : artist
            let genreNote = "\(subject) accounts for \(FormatSupport.formatPercent(primary.shareOfWindowGenre)) of \(primary.name) time (\(FormatSupport.formatMinutes(milliseconds: primary.milliseconds)) of \(FormatSupport.formatMinutes(milliseconds: primary.windowMilliseconds))) in this window."
            if genreNoteLabel.stringValue != genreNote { genreNoteLabel.stringValue = genreNote }
            if genreNoteBox.isHidden { genreNoteBox.isHidden = false }
        } else if !genreNoteBox.isHidden {
            genreNoteBox.isHidden = true
        }
    }

    func effectiveHomePeriod(for s: DashboardSnapshot) -> ListeningPeriod? {
        if let period = store.period { return period }
        guard s.range != .allTime else { return nil }
        let start = CivilDate.fromDayNumber(s.windowStartDayNumber)
        let end = CivilDate.fromDayNumber(s.endDayNumber)
        let tomorrow = CivilDate.fromDayNumber(s.endDayNumber + 1)
        let endsAtCutoff = s.endDayNumber == store.endDayNumber
        if start.year == end.year && start.month == end.month && start.day == 1
            && (endsAtCutoff || tomorrow.day == 1) {
            return ListeningPeriod.month(year: start.year, month: start.month, in: store)
        }
        if start.year == end.year && start.month == 1 && start.day == 1
            && (endsAtCutoff || (end.month == 12 && end.day == 31)) {
            return ListeningPeriod.year(start.year, in: store)
        }
        return nil
    }

    func currentHomeSongScope(for s: DashboardSnapshot, effectivePeriod: ListeningPeriod? = nil) -> HomeSongScope? {
        guard s.selectedArtist == nil && !s.selectedArtistIsUnknown else {
            return nil
        }
        if let period = effectivePeriod ?? effectiveHomePeriod(for: s) {
            guard period.days == s.windowStartDayNumber...s.endDayNumber else { return nil }
            let start = CivilDate.fromDayNumber(s.windowStartDayNumber)
            let end = CivilDate.fromDayNumber(s.endDayNumber)
            let next = CivilDate.fromDayNumber(s.endDayNumber + 1)
            guard start.day == 1 || s.windowStartDayNumber == store.allTimeStartDayNumber,
                  next.day == 1 || s.endDayNumber == store.endDayNumber else { return nil }
            switch period.kind {
            case .year:
                guard start.year == end.year,
                      start.month == 1 || s.windowStartDayNumber == store.allTimeStartDayNumber,
                      end.month == 12 || s.endDayNumber == store.endDayNumber else { return nil }
                return .year(period.startYear)
            case .month:
                guard start.year == end.year, start.month == end.month else { return nil }
                return .month(period.startYear, period.startMonth)
            case .era: return nil
            }
        }
        guard s.range == .allTime, s.windowStartDayNumber == store.allTimeStartDayNumber,
              s.endDayNumber == store.endDayNumber else { return nil }
        return .all
    }

    func applyHomeOrCalendarChrome() {
        let isHome = currentSection == .overview
        utilityBar.isHidden = true
        utilityBarHeightConstraint?.constant = 0
        for view in homeOnlyViews { view.isHidden = !isHome }
        breakdownSplitView?.genresOnly = true
        genreContentView?.hidesDonut = true
        genreContentView?.prefersWideLayout = false
        homePlaylistsView.update(insights: homeLibraryInsights, covers: covers, resolved: hasLoadedHomeLibrary)
        homeRankings.isHidden = !isHome
        breakdownSection.isHidden = !isHome
    }

    func updateMusicInspectorLayout() {
        let isVisible = musicDetailCoordinator.isVisible
        musicDetailDivider.isHidden = !isVisible
        let containerWidth = detailContainer.bounds.width
        let shouldDock = isVisible && (containerWidth == 0 || containerWidth >= Self.musicInspectorDockMinWidth)
        if shouldDock {
            mainAreaTrailingToDetail?.isActive = false
            mainAreaTrailingToInspector?.isActive = true
        } else {
            mainAreaTrailingToInspector?.isActive = false
            mainAreaTrailingToDetail?.isActive = true
        }
        updateHomeResponsiveSpacing()
    }

    func updateHomeResponsiveSpacing() {
        guard let stack = mainStackRef else { return }
        let isHome = currentSection == .overview
        guard isHome else {
            mainStackTopConstraint?.constant = 18
            mainStackBottomConstraint?.constant = -34
            stack.spacing = 20
            return
        }
        let availableHeight = detailContainer.bounds.height
        let availableWidth = mainAreaContainer.bounds.width > 0 ? mainAreaContainer.bounds.width : detailContainer.bounds.width
        let tight = (availableHeight > 0 && availableHeight < 740) || (availableWidth > 0 && availableWidth < 860)
        mainStackTopConstraint?.constant = tight ? 10 : 14
        mainStackBottomConstraint?.constant = tight ? -14 : -16
        let gap: CGFloat = tight ? 12 : 18
        stack.spacing = gap
        stack.setCustomSpacing(gap, after: homeMetricsRow)
        stack.setCustomSpacing(gap, after: homeChartsPair)
        stack.setCustomSpacing(tight ? 10 : 14, after: homeRankings)
    }

    func openCalendar(for bucket: HomeActivityBucket) {
        guard let start = CivilDate.parseISO(bucket.isoStart) else { return }
        let granularity = homeChartsPair.activityChart.series.granularity
        navigation.select(.years, preferredYear: start.year)
        switch granularity {
        case .year:
            drillIntoYear(start.year)
        case .month, .week:
            drillIntoMonth(year: start.year, month: start.month)
        case .day:
            drillIntoMonth(year: start.year, month: start.month, selectDayISO: bucket.isoStart)
        }
    }

    func currentHomeDatabaseState(for s: DashboardSnapshot) -> HomeDatabaseState? {
        guard let state = homeDatabaseCoordinator.state,
              state.request.matches(s, sourcePath: store.sourcePath),
              state.request.fingerprint == SnapshotGeneration.sourceFingerprint(beside: state.request.sourcePath)
        else { return nil }
        return state
    }

    private func applyHomeDatabaseState(
        _ state: HomeDatabaseState?, snapshot s: DashboardSnapshot, scope: HomeSongScope?
    ) {
        updateHomeMetrics(for: s, scope: scope, database: state)
        homeChartsPair.applyDatabase(state)
        homeRankings.applyDatabase(state)
        homePlaylistsView.apply(state, loading: false, covers: covers)
        updateGenreBreakdown(for: s, genres: state?.genres, partial: state?.coveragePolicy.activity.current == .partial)
    }

    func updateHomeMetrics(
        for s: DashboardSnapshot,
        scope: HomeSongScope?,
        database: HomeDatabaseState? = nil,
        request: HomeDatabaseRequest? = nil
    ) {
        let effectivePeriod = effectiveHomePeriod(for: s)
        let title: String
        let span: String
        if let period = effectivePeriod {
            title = period.title
            span = period.span
        } else if s.range == .allTime {
            title = "All Time"
            span = s.dateSpanLabel
        } else {
            title = s.range.label
            span = s.dateSpanLabel
        }
        let activeDatabase = database ?? currentHomeDatabaseState(for: s)
        let coverageNote: String?
        if let policy = activeDatabase?.coveragePolicy {
            switch (policy.activity.current, policy.dailyTracks.current) {
            case (.full, .full): coverageNote = nil
            case (.none, .none): coverageNote = "No coverage"
            case (.full, .none): coverageNote = "Play Activity only"
            case (.none, .full): coverageNote = "Daily Tracks only"
            default: coverageNote = "Partial coverage"
            }
        } else if scope != nil, let songsThrough = homeSongsArchive?.through, songsThrough < s.endDateISO {
            let short = CivilDate.parseISO(songsThrough)?.shortMonthDay ?? songsThrough
            coverageNote = "Songs through \(short)"
        } else {
            coverageNote = nil
        }
        let data = HomeMetricsBuilder.build(
            store: store,
            snapshot: s,
            effectivePeriod: effectivePeriod,
            scope: scope,
            statsArchive: homeStatsArchive,
            songsArchive: homeSongsArchive,
            songScopeIndex: homeSongScopeIndex.isEmpty ? nil : homeSongScopeIndex,
            database: activeDatabase,
            request: request ?? activeDatabase?.request
        )
        let comparisonCues = Set([data.listeningDelta, data.artistsDelta, data.playsDelta, data.songsDelta]
            .compactMap { delta -> String? in
                guard let text = delta?.text, let idx = text.firstIndex(of: " ") else { return nil }
                let suffix = text[idx...].trimmingCharacters(in: .whitespaces)
                return suffix.isEmpty ? nil : suffix
            }
        )
        let comparisonCue = comparisonCues.count == 1 ? comparisonCues.first : nil
        let headerSpan = comparisonCue.map { span.isEmpty ? $0 : "\(span) · \($0)" } ?? span
        homeHeaderView.update(
            title: title,
            span: headerSpan,
            coverageNote: coverageNote,
            activeArtist: s.selectedArtist
        )
        homeMetricsRow.update(data: data)
    }

    func presentGenreArtistsPopover(for genre: GenreStat, from anchor: NSView) {
        let targetName = HomeMetricsBuilder.canonicalGenreName(genre.name).lowercased()
        let matches = store.snapshot.rankedArtists
            .filter { !$0.isUnknown && HomeMetricsBuilder.canonicalGenreName($0.genre).lowercased() == targetName }
            .prefix(10)
        let menu = NSMenu(title: genre.name)
        let header = NSMenuItem(title: "\(genre.name) · Top Artists", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        if matches.isEmpty {
            let empty = NSMenuItem(title: "No primary artists in this period", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for artist in matches {
                let dur = FormatSupport.formatDuration(milliseconds: artist.milliseconds)
                let item = NSMenuItem(title: "\(artist.name)  ·  \(dur)", action: #selector(openGenreArtistMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = artist.name
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 8, y: anchor.bounds.height + 2), in: anchor)
    }

    @objc private func openGenreArtistMenuItem(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        openArtistDetail(name)
    }
}
