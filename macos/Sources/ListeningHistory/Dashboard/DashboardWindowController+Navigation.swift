import AppKit

extension DashboardWindowController {
    private typealias SectionVisit = DashboardNavigationRouter.SectionVisit
    private typealias DateDestination = DashboardNavigationRouter.DateDestination

    var canNavigateBack: Bool { navigation.backButton.isEnabled }
    var canNavigateForward: Bool { navigation.forwardButton.isEnabled }

    func canSelectSection(_ section: HistorySection) -> Bool {
        !section.isWorkInProgress && navigation.button(for: section)?.isEnabled == true
    }

    func selectSection(_ section: HistorySection) {
        navigation.select(section)
    }

    func configureNavigation(in window: DashboardWindow) {
        navigation.backButton.target = self
        navigation.backButton.action = #selector(navigateBack)
        navigation.forwardButton.target = self
        navigation.forwardButton.action = #selector(navigateForward)
        homeRankings.onExpansionChange = { [weak self] in self?.updateHistoryButtons() }
        window.onNavigateForward = { [weak self] in
            guard let self else { return false }
            let canAdvanceDate = !self.musicDetailCoordinator.isVisible
                && (self.currentSection == .overview || self.currentSection == .years)
            while true {
                switch self.navigationRouter.resolveForward(
                    currentVisit: self.visit,
                    canAdvanceDate: canAdvanceDate
                ) {
                case .expandRankings(let kind, let query):
                    self.homeRankings.expand(kind, query: query)
                    self.updateHistoryButtons()
                    return true
                case .musicDetail:
                    if self.musicDetailCoordinator.handleForward() { return true }
                case .restoreDate(let next):
                    self.applyDateDestination(next)
                    return true
                case .restoreSection(let target):
                    self.restoreSectionVisit(target)
                    return true
                case .none:
                    return self.musicDetailCoordinator.handleForward()
                        || self.stepForward()
                        || self.traverseSections(forward: true)
                }
            }
        }
        window.onNavigateBack = { [weak self] in
            guard let self else { return false }
            if self.musicDetailCoordinator.handleBack() {
                self.navigationRouter.recordMusicBack()
                self.updateHistoryButtons()
                return true
            }
            if (self.currentSection == .overview || self.currentSection == .years), self.stepBack() {
                return true
            }
            return self.traverseSections(forward: false)
        }
        window.onEscapePressed = { [weak self] in
            self?.handleEscape() ?? false
        }
        window.onShortcut = { [weak self] command in
            guard let self else { return false }
            switch command {
            case .range(let range):
                guard self.currentSection == .overview else { return false }
                self.setRange(range)
                return true
            case .reset:
                self.resetView()
                return true
            case .toggleSidebar:
                self.navigation.toggleSidebar()
                return true
            }
        }
    }

    @objc func navigateBack() { _ = (window as? DashboardWindow)?.onNavigateBack?() }
    @objc func navigateForward() { _ = (window as? DashboardWindow)?.onNavigateForward?() }

    func updateHistoryButtons() {
        let calendar = currentSection == .overview || currentSection == .years
        navigation.backButton.isEnabled = navigationRouter.canGoBack(
            isCalendarSection: calendar,
            hasSelectedDay: selectedDayISO != nil,
            hasExpandedRankings: homeRankings.expanded != nil,
            musicDetailVisible: musicDetailCoordinator.isVisible
        )
        navigation.forwardButton.isEnabled = navigationRouter.canGoForward(
            isCalendarSection: calendar,
            musicDetailCanGoForward: musicDetailCoordinator.canGoForward
        )
        navigation.backButton.contentTintColor = navigation.backButton.isEnabled
            ? Theme.textPrimary : Theme.textTertiary.withAlphaComponent(0.45)
        navigation.forwardButton.contentTintColor = navigation.forwardButton.isEnabled
            ? Theme.textPrimary : Theme.textTertiary.withAlphaComponent(0.45)
    }

    private var visit: SectionVisit {
        SectionVisit(section: currentSection, date: currentDateDestination, ahead: navigationRouter.forwardDates,
                     overviewScroll: navigationRouter.overviewScrollOrigin, yearScroll: navigationRouter.yearScrollOrigin,
                     range: store.selectedRange, days: store.customDayCount, artist: store.selectedArtistIndex,
                     homeYear: homeYear, showingYear: showingHomeYear,
                     songsQuery: songsView?.explorer.query,
                     songsSort: songsView?.explorer.sort,
                     songsSelectionID: songsView?.explorer.selectedSongID,
                     songsScrollY: songsView?.scrollView.contentView.bounds.origin.y,
                     artistsQuery: artistsView?.store.query,
                     artistsSort: artistsView?.store.sortIndex,
                     albumsQuery: albumsView?.store.query,
                     albumsSort: albumsView?.store.sortIndex,
                     libraryScrollY: libraryView?.scrollView.contentView.bounds.origin.y,
                     music: musicDetailCoordinator.location,
                     songsScopedFilter: currentSection == .songs ? navigationRouter.songsScopedFilter : nil,
                     artistsScopedFilter: currentSection == .artists ? navigationRouter.artistsScopedFilter : nil,
                     expandedRanking: homeRankings.expanded,
                     expandedRankingQuery: homeRankings.expandedQuery,
                     focusID: (window?.firstResponder as? NSView)?.identifier?.rawValue)
    }

    private func restoreVerticalScroll(_ scrollView: NSScrollView, y: CGFloat?) {
        guard let y else { return }
        scrollView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let maxY = max(0, (scrollView.documentView?.bounds.height ?? 0) - clip.bounds.height)
        let clamped = min(max(0, y), maxY)
        clip.setBoundsOrigin(NSPoint(x: 0, y: clamped))
        scrollView.reflectScrolledClipView(clip)
    }

    func recordSectionDeparture() {
        guard !navigationRouter.restoringVisit, !session.isRestoring else { return }
        navigationRouter.recordSectionDeparture(visit)
        musicDetailCoordinator.discardForwardRoutes()
    }

    @discardableResult
    func traverseSections(forward: Bool) -> Bool {
        let current = visit
        let target = forward
            ? navigationRouter.consumeSectionForward(currentVisit: current)
            : navigationRouter.consumeSectionBack(currentVisit: current)
        guard let target else { return false }
        restoreSectionVisit(target)
        return true
    }

    private func restoreSectionVisit(_ target: SectionVisit) {
        navigationRouter.restoringVisit = true
        defer { navigationRouter.restoringVisit = false; updateHistoryButtons() }
        navigationRouter.songsScopedFilter = target.songsScopedFilter
        navigationRouter.artistsScopedFilter = target.artistsScopedFilter
        navigationRouter.songsScopedLoadedFilter = nil
        navigationRouter.songsScopedLoadingFilter = nil
        navigationRouter.artistsScopedLoadedFilter = nil
        navigationRouter.artistsScopedLoadingFilter = nil
        navigationRouter.preserveScopedFilterOnNextShow = nil
        homeYear = target.homeYear
        showingHomeYear = target.showingYear
        navigationRouter.overviewScrollOrigin = target.overviewScroll
        navigationRouter.yearScrollOrigin = target.yearScroll
        navigation.select(target.section, preferredYear: target.date.period?.startYear)
        periodNavigation = target.date.navigation
        navigationRouter.forwardDates = target.ahead
        if target.section == .overview || target.section == .years {
            if let period = target.date.period { store.selectPeriod(period) }
            else if let days = target.days, target.range == .custom { _ = store.setCustomRange(days: days) }
            else { _ = store.setRange(target.range) }
            if store.selectedArtistIndex != target.artist {
                if let artist = target.artist { _ = store.toggleArtist(index: artist) }
                else { _ = store.clearArtistFilter() }
            }
            selectedDayISO = target.date.day
            render(store.snapshot)
            restoreScroll(target.date.origin)
        } else if target.section == .songs {
            let restore = SongsVisitRestore(
                query: target.songsQuery,
                sort: target.songsSort,
                selectionID: target.songsSelectionID,
                scrollY: target.songsScrollY
            )
            restoreSongsVisit(restore)
        } else if target.section == .artists, let artists = artistsView {
            if let sort = target.artistsSort { artists.store.setSort(sort) }
            if let query = target.artistsQuery { artists.store.setQuery(query) }
        } else if target.section == .albums, let albums = albumsView {
            if let sort = target.albumsSort { albums.store.setSort(sort) }
            if let query = target.albumsQuery { albums.store.setQuery(query) }
        } else if target.section == .library, let library = libraryView {
            restoreVerticalScroll(library.scrollView, y: target.libraryScrollY)
        }
        if target.section == .overview {
            if let kind = target.expandedRanking {
                homeRankings.expand(kind, query: target.expandedRankingQuery ?? "")
            } else {
                _ = homeRankings.collapseIfNeeded()
            }
        }
        musicDetailCoordinator.restore(target.music)
        saveSessionState()
    }

    func discardForwardDates() {
        navigationRouter.discardForward(preservingSections: navigationRouter.restoringVisit)
        musicDetailCoordinator.discardForwardRoutes()
    }

    private var currentDateDestination: DateDestination {
        DateDestination(navigation: periodNavigation, period: store.period,
                        day: selectedDayISO, origin: scrollView.contentView.bounds.origin)
    }

    private func applyDateDestination(_ next: DateDestination) {
        if let period = next.period { store.selectPeriod(period) }
        selectedDayISO = next.day
        render(store.snapshot)
        restoreScroll(next.origin)
        saveSessionState()
    }

    @discardableResult
    func stepForward() -> Bool {
        guard !musicDetailCoordinator.isVisible, currentSection == .overview || currentSection == .years,
              let next = navigationRouter.consumeForwardDate() else { return false }
        applyDateDestination(next)
        return true
    }

    private func restoreScroll(_ origin: NSPoint) {
        scrollView.layoutSubtreeIfNeeded()
        scrollDocument.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let maxY = max(0, (scrollView.documentView?.bounds.height ?? 0) - clip.bounds.height)
        let target = NSPoint(x: origin.x, y: min(max(0, origin.y), maxY))
        clip.setBoundsOrigin(target)
        scrollView.reflectScrolledClipView(clip)
    }

    func drillIntoYear(_ year: Int) {
        discardForwardDates()
        guard let period = ListeningPeriod.year(year, in: store) else { return }
        let fromOverview = currentSection == .overview && store.period == nil
        if fromOverview {
            captureOverviewContextIfNeeded()
            navigationRouter.overviewScrollOrigin = scrollView.contentView.bounds.origin
        }
        periodNavigation.beginYearDrill(fromOverview: fromOverview)
        selectedDayISO = nil
        store.selectPeriod(period)
        render(store.snapshot)
        restoreScroll(.zero)
        saveSessionState()
    }

    func drillIntoMonth(year: Int, month: Int, selectDayISO: String? = nil) {
        discardForwardDates()
        guard let monthPeriod = ListeningPeriod.month(year: year, month: month, in: store) else { return }
        let existingYear = store.period?.kind == .year ? store.period : nil
        if existingYear != nil {
            navigationRouter.yearScrollOrigin = scrollView.contentView.bounds.origin
        } else if store.period == nil && currentSection == .overview {
            captureOverviewContextIfNeeded()
            navigationRouter.overviewScrollOrigin = scrollView.contentView.bounds.origin
            periodNavigation.beginYearDrill(fromOverview: true)
        }
        if store.period != nil || currentSection != .overview {
            periodNavigation.recordMonthDrill(existingYearPeriod: existingYear, targetYear: year) {
                ListeningPeriod.year(year, in: store)
            }
        }
        selectedDayISO = selectDayISO
        store.selectPeriod(monthPeriod)
        render(store.snapshot)
        updateCalendarJournal(for: store.snapshot)
        calendarJournalView.scrollToMonth(year: year, month: month)
        if let selectDayISO {
            _ = selectDay(selectDayISO)
            calendarJournalView.scrollToDay(iso: selectDayISO)
        }
        saveSessionState()
    }

    @discardableResult
    func stepBack() -> Bool {
        let expandedRankings: (kind: HomeRankingKind, query: String)?
        if let kind = homeRankings.expanded, !homeRankings.isHidden {
            expandedRankings = (kind, homeRankings.expandedQuery)
        } else {
            expandedRankings = nil
        }
        switch navigationRouter.resolveBack(
            expandedRankings: expandedRankings,
            selectedDayISO: selectedDayISO,
            currentDate: currentDateDestination
        ) {
        case .collapseRankings:
            _ = homeRankings.collapseIfNeeded()
            updateHistoryButtons()
            return true
        case .clearDay:
            return clearSelectedDay()
        case .restorePeriod(let destination):
            applyDrilledPeriodDestination(destination)
            return true
        case .restoreSection(let target):
            restoreSectionVisit(target)
            return true
        case .none:
            return false
        }
    }

    @discardableResult
    func stepBackFromDrilledPeriod() -> Bool {
        let previous = currentDateDestination
        guard let destination = navigationRouter.resolveDrilledPeriodBack(currentDate: previous) else {
            return false
        }
        applyDrilledPeriodDestination(destination)
        return true
    }

    private func applyDrilledPeriodDestination(_ destination: PeriodNavigationState.BackDestination) {
        switch destination {
        case .parent(let parent):
            store.selectPeriod(parent)
        case .overview:
            restoreOverviewContext()
        }
        render(store.snapshot)
        restoreScroll(destination == .overview ? navigationRouter.overviewScrollOrigin : navigationRouter.yearScrollOrigin)
        saveSessionState()
    }

    func toggleSidebar(animated: Bool = true) {
        navigation.toggleSidebar(animated: animated)
    }

    @discardableResult
    func handleEscape() -> Bool {
        if musicDetailCoordinator.handleBack() {
            return true
        }
        if currentSection != .overview && currentSection != .years {
            if !traverseSections(forward: false) {
                navigation.select(.overview)
            }
            return true
        }
        if stepBack() {
            return true
        }
        return clearArtistFilter()
    }
}
