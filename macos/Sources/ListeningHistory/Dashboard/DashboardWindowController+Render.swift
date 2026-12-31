import AppKit

extension DashboardWindowController {

    func updateResetControlState() {
        updateHistoryButtons()
        resetMenuItem?.isEnabled = isResetAvailable
    }

    func render(_ s: DashboardSnapshot) {
        navigation.update(s)

        let activePeriodForTitle = effectiveHomePeriod(for: s)
        let topDateTitle: String
        if let period = activePeriodForTitle {
            topDateTitle = period.title
        } else if s.range == .allTime {
            topDateTitle = "All Time"
        } else {
            topDateTitle = s.dateSpanLabel
        }
        unifiedTopBar?.setSectionTitle(currentSection.title, animated: false)
        let activeDateTag: Int
        if let period = store.period {
            activeDateTag = period.kind == .year ? period.startYear : Int.min
        } else {
            activeDateTag = s.range.rawValue
        }
        homeHeaderView.updateDate(title: topDateTitle, activeTag: activeDateTag)

        updateResetControlState()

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
        let databaseState: HomeDatabaseState?
        if usesSynchronousHomeDatabase {
            databaseState = homeDatabaseCoordinator.resolveSynchronously(context)
        } else {
            let resolved = homeDatabaseCoordinator.resolve(
                context,
                onProgress: { [weak self] state in
                    guard let self, let context, self.currentSection == .overview,
                          self.homeDatabaseCoordinator.request == context,
                          context.matches(self.store.snapshot, sourcePath: self.store.sourcePath) else { return }
                    self.applyHomeDatabaseState(state, snapshot: self.store.snapshot, scope: scope)
                },
                onChange: { [weak self] state in
                    guard let self, let context, self.currentSection == .overview,
                          self.homeDatabaseCoordinator.request == context,
                          context.matches(self.store.snapshot, sourcePath: self.store.sourcePath) else { return }
                    self.applyHomeDatabaseState(state, snapshot: self.store.snapshot, scope: scope)
                }
            )
            databaseState = resolved ?? (context == nil ? nil : currentHomeDatabaseState(for: s))
        }
        applyHomeOrCalendarChrome()
        updateHomeResponsiveSpacing()
        let isDatabaseLoading = isHome && context != nil && databaseState == nil && homeDatabaseCoordinator.isLoading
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
            database: databaseState,
            loading: isDatabaseLoading
        )
        homeRankings.recoveryActionTitle = homeYear.map { "Switch to \($0.title)" } ?? "Switch to All Time"
        homeRankings.configure(scope: scope, snapshot: s, catalog: artworkCatalog, covers: covers, alwaysShow: isHome)
        homeRankings.setDatabaseLoading(isDatabaseLoading)
        homeRankings.applyDatabase(databaseState)
        homePlaylistsView.apply(
            databaseState,
            loading: databaseState?.isPending(.playlists) ?? homeDatabaseCoordinator.isLoading,
            covers: covers
        )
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
        if genreSubtitleLabel.stringValue != genreSubtitle { genreSubtitleLabel.stringValue = genreSubtitle }
        let genreHelp: String? = partial ? "Partial Play Activity coverage in this selection." : nil
        genreSubtitleLabel.toolTip = genreHelp
        genreSubtitleLabel.setAccessibilityHelp(genreHelp)

        while genreRowViews.count < displayedGenres.count {
            let row = GenreRowView()
            genreRowsStack.addArrangedSubview(row)
            genreRowViews.append(row)
        }
        for (i, row) in genreRowViews.enumerated() {
            if i < displayedGenres.count {
                let genre = displayedGenres[i]
                row.isHidden = false
                row.configure(genre: genre)
                row.setHighlighted(false)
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
        for view in homeOnlyViews { view.isHidden = !isHome }
        homePlaylistsView.update(insights: homeLibraryInsights, covers: covers, resolved: hasLoadedHomeLibrary)
        homeRankings.isHidden = !isHome
        breakdownSection.isHidden = !isHome
    }

    /// Docks, slides and (when needed) makes room for the music detail panel.
    /// `animated` only takes effect for a visible window with Reduce Motion off;
    /// otherwise the final state is applied synchronously.
    func updateMusicInspectorLayout(animated: Bool = false) {
        let state = inspectorLayout
        guard let trailing = state.trailing else { return }
        let visible = musicDetailCoordinator.isVisible
        let hidden = musicDetailHost.isHidden
        let width = Self.musicInspectorWidth

        // Finish any in-flight slide so we start from a settled state.
        state.settler.settle()

        let wasOpen = state.isOpen
        if visible && !wasOpen {
            captureInspectorScrollAnchor()
            state.userToggledSidebar = false
        }

        let sidebarChanged = adjustSidebarForInspector(visible: visible)
        _ = sidebarChanged

        let containerWidth = detailContainer.bounds.width
        let canDock = containerWidth == 0 || containerWidth >= Self.musicInspectorDockMinWidth
        let dock = visible ? canDock : state.docked
        state.docked = dock
        state.isOpen = visible
        if dock {
            mainAreaTrailingToDetail?.isActive = false
            mainAreaTrailingToInspector?.isActive = true
        } else {
            mainAreaTrailingToInspector?.isActive = false
            mainAreaTrailingToDetail?.isActive = true
        }

        let target: CGFloat = visible ? 0 : width
        let shouldAnimate = animated
            && window?.isVisible == true
            && !Motion.reducedMotion(reduceMotionOverride)
            && trailing.constant != target
        if visible {
            // Opening starts fully off-screen (unless interrupting a close mid-slide).
            if hidden || !wasOpen && trailing.constant > width { trailing.constant = width }
            musicDetailDivider.isHidden = false
            startInspectorScrollTracking()
        }

        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            trailing.constant = target
            if !visible {
                state.docked = false
                self.mainAreaTrailingToInspector?.isActive = false
                self.mainAreaTrailingToDetail?.isActive = true
                self.musicDetailDivider.isHidden = true
                state.finishHide?()
                state.finishHide = nil
                self.playlistDetailPanel.hide()
            }
            self.detailContainer.layoutSubtreeIfNeeded()
            self.restoreInspectorScrollAnchor()
            if !visible { self.stopInspectorScrollTracking() }
            self.updateHomeResponsiveSpacing()
        }
        if shouldAnimate {
            state.settler.animate(
                duration: Motion.standard,
                curve: .standard,
                changes: { trailing.animator().constant = target },
                settle: finish
            )
        } else {
            trailing.constant = target
            detailContainer.layoutSubtreeIfNeeded()
            finish()
        }
        updateHomeResponsiveSpacing()
    }

    /// Collapses the sidebar to its rail when that is what lets the panel dock,
    /// and puts it back on close. Not persisted and never fights a manual toggle.
    @discardableResult
    private func adjustSidebarForInspector(visible: Bool) -> Bool {
        let state = inspectorLayout
        let gain = HistoryNavigation.expandedWidth - HistoryNavigation.collapsedWidth
        let width = detailContainer.bounds.width
        if !visible {
            state.userToggledSidebar = false
        }
        if visible, width > 0, width < Self.musicInspectorDockMinWidth,
           !navigation.isSidebarCollapsed, !state.userToggledSidebar,
           width + gain >= Self.musicInspectorDockMinWidth {
            state.applyingSidebarChange = true
            navigation.setSidebarCollapsed(true, animated: false)
            state.applyingSidebarChange = false
            state.autoCollapsedSidebar = true
            return true
        }
        let roomToRestore = visible && width > 0 && width - gain >= Self.musicInspectorDockMinWidth
        if state.autoCollapsedSidebar, !visible || roomToRestore {
            state.autoCollapsedSidebar = false
            if navigation.isSidebarCollapsed {
                state.applyingSidebarChange = true
                navigation.setSidebarCollapsed(false, animated: false)
                state.applyingSidebarChange = false
            }
            return true
        }
        return false
    }

    // MARK: Scroll anchoring

    /// Remembers which Overview view the user just clicked and where it sits in
    /// the viewport, so opening/closing the panel does not move it.
    private func captureInspectorScrollAnchor() {
        inspectorLayout.anchor = nil
        guard currentSection == .overview, let window,
              let event = NSApp.currentEvent, event.window === window,
              event.type == .leftMouseUp || event.type == .leftMouseDown,
              let host = scrollDocument.superview else { return }
        let point = host.convert(event.locationInWindow, from: nil)
        guard let hit = scrollDocument.hitTest(point), hit !== scrollDocument else { return }
        inspectorLayout.anchor = (hit, inspectorViewportY(of: hit))
    }

    private func inspectorViewportY(of view: NSView) -> CGFloat {
        let clip = scrollView.contentView
        let rect = view.convert(view.bounds, to: clip)
        return (clip.isFlipped ? rect.minY : rect.maxY) - clip.bounds.origin.y
    }

    func restoreInspectorScrollAnchor() {
        guard let anchor = inspectorLayout.anchor, anchor.view.window === window else { return }
        let clip = scrollView.contentView
        let delta = inspectorViewportY(of: anchor.view) - anchor.offset
        guard abs(delta) > 0.5 else { return }
        let maxY = max(0, scrollDocument.frame.height - clip.bounds.height)
        let y = min(max(clip.bounds.origin.y + (clip.isFlipped ? delta : -delta), 0), maxY)
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    private func startInspectorScrollTracking() {
        guard inspectorLayout.frameObserver == nil, inspectorLayout.anchor != nil else { return }
        scrollDocument.postsFrameChangedNotifications = true
        inspectorLayout.frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scrollDocument, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreInspectorScrollAnchor() }
        }
    }

    private func stopInspectorScrollTracking() {
        if let observer = inspectorLayout.frameObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        inspectorLayout.frameObserver = nil
        inspectorLayout.anchor = nil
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
        let targetPeriod: ListeningPeriod?
        switch granularity {
        case .year:
            targetPeriod = ListeningPeriod.year(start.year, in: store)
        case .month, .week, .day:
            targetPeriod = ListeningPeriod.month(year: start.year, month: start.month, in: store)
        }
        guard let targetPeriod else { return }
        navigation.select(.years, preferredYear: start.year)
        discardForwardDates()
        selectedDayISO = granularity == .day ? bucket.isoStart : nil
        periodNavigation.clearDrill()
        store.selectPeriod(targetPeriod)
        render(store.snapshot)
        updateCalendarJournal(for: store.snapshot)
        calendarJournalView.scrollToMonth(year: start.year, month: start.month)
        if let day = selectedDayISO {
            _ = selectDay(day)
            calendarJournalView.scrollToDay(iso: day)
        }
        saveSessionState()
    }

    func currentHomeDatabaseState(for s: DashboardSnapshot) -> HomeDatabaseState? {
        guard let state = homeDatabaseCoordinator.displayState,
              state.request.matches(s, sourcePath: store.sourcePath),
              state.request.fingerprint == SnapshotResolver.sourceFingerprint(beside: state.request.sourcePath)
        else { return nil }
        return state
    }

    private func applyHomeDatabaseState(
        _ state: HomeDatabaseState?, snapshot s: DashboardSnapshot, scope: HomeSongScope?
    ) {
        let isDatabaseLoading = state == nil && homeDatabaseCoordinator.isLoading
        updateHomeMetrics(for: s, scope: scope, database: state)
        homeChartsPair.applyDatabase(state, loading: isDatabaseLoading)
        homeRankings.setDatabaseLoading(isDatabaseLoading)
        homeRankings.applyDatabase(state)
        homePlaylistsView.apply(
            state,
            loading: state?.isPending(.playlists) ?? homeDatabaseCoordinator.isLoading,
            covers: covers
        )
        updateGenreBreakdown(for: s, genres: state?.genres,
                             partial: state?.coveragePolicy.activity.current == .partial)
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
        let data = HomeMetricsBuilder.build(
            store: store,
            snapshot: s,
            effectivePeriod: effectivePeriod,
            scope: scope,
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
            activeArtist: s.selectedArtist
        )
        let coverageScope: HomeListeningCoverageScope? = {
            guard ListeningDatabaseLocation.url(beside: store.sourcePath) != nil else { return nil }
            let startDate = CivilDate.fromDayNumber(s.windowStartDayNumber).isoString
            let endDate = CivilDate.fromDayNumber(s.endDayNumber).isoString
            let query = activeDatabase?.request.currentQuery ?? ListeningQuery(
                startDate: startDate,
                endDate: endDate,
                artist: s.selectedArtistIsUnknown ? nil : s.selectedArtist,
                artistIsUnknown: s.selectedArtistIsUnknown
            )
            return HomeListeningCoverageScope(
                title: title,
                spanLabel: span,
                query: query,
                isAllTime: effectivePeriod == nil && s.range == .allTime
            )
        }()
        homeMetricsRow.update(data: data, coverageScope: coverageScope)
    }

    func makeGenreArtistsMenu(for genre: GenreStat) -> NSMenu {
        let targetName = HomeMetricsBuilder.canonicalGenreName(genre.name).lowercased()
        let matches = store.snapshot.rankedArtists
            .filter { !$0.isUnknown && HomeMetricsBuilder.canonicalGenreName($0.genre).lowercased() == targetName }
            .prefix(10)
        let menu = NSMenu(title: genre.name)
        menu.autoenablesItems = false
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
                let item = NSMenuItem(
                    title: "\(artist.name)  ·  \(dur)",
                    action: #selector(openGenreArtistFromMenu(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = artist.name
                item.isEnabled = true
                item.toolTip = "Open artist detail for \(artist.name)"
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc func openGenreArtistFromMenu(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        openArtistDetail(name)
    }
}
