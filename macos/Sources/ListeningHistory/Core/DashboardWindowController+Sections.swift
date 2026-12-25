import AppKit
import QuartzCore

extension DashboardWindowController {
    // MARK: - Sections

    func startTopographyLoad() {
        topographyLoadTask?.cancel()
        let path = store.sourcePath
        topographyLoadTask = Task.detached(priority: .utility) { [weak self] in
            let archive = TopographyArchive.load(beside: path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.applyTopography(archive)
            }
        }
    }

    func applyTopography(_ archive: TopographyArchive?) {
        homeRhythm.archive = archive
        if currentSection == .overview {
            homeRhythm.isHidden = true
        } else {
            homeRhythm.update(store.snapshot, period: store.period)
        }
        homeChartsPair.topographyArchive = archive
        homeChartsPair.update(
            snapshot: store.snapshot,
            period: effectiveHomePeriod(for: store.snapshot),
            selectedDayISO: selectedDayISO,
            database: currentHomeDatabaseState(for: store.snapshot)
        )
        guard let archive, archive.totalMs > 0 else {
            hasTopographyData = false
            topographySection.isHidden = true
            return
        }
        hasTopographyData = true
        topographyView.configure(archive: archive)
        weeklyRhythmView.configure(archive: archive)
        environmentView.configure(archive: archive)
        topographySection.isHidden = currentSection == .overview
    }

    func startArtworkCatalogLoad() {
        artworkCatalogTask?.cancel()
        let path = store.sourcePath
        artworkCatalogTask = Task { [weak self] in
            let catalog = await ArtworkCatalogIndex.load(beside: path)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.artworkCatalog = catalog
                if catalog != nil {
                    self.render(self.store.snapshot)
                }
            }
        }
    }

    func startBackgroundPreloads() {
        guard let sourcePath = store.sourcePath,
              URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" else {
            return
        }
        // Idle-time preload of the remaining sibling handoffs once the first
        // frame has settled; cancelled automatically if the window goes away.
        sectionPreloadTask?.cancel()
        sectionPreloadGeneration &+= 1
        let preloadGeneration = sectionPreloadGeneration
        let loader = sectionLoader
        let expectedTotal = store.computeTotalMilliseconds(for: .allTime)
        sectionPreloadTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            _ = await loader.loadErasReport(
                sourcePath: sourcePath,
                expectedRecordedMilliseconds: expectedTotal
            )
            guard !Task.isCancelled else { return }
            _ = await loader.loadReplaySources(sourcePath: sourcePath)
            guard !Task.isCancelled else { return }
            let shouldLoadDiscovery = await MainActor.run {
                guard let self, self.sectionPreloadGeneration == preloadGeneration,
                      !self.usesSynchronousStatisticsCapture else { return false }
                return true
            }
            guard shouldLoadDiscovery, !Task.isCancelled else { return }
            _ = await loader.loadDiscoveryArchive(sourcePath: sourcePath)
        }

        // Preload Statistics and Song Explorer archives off main actor so opening
        // Statistics stays instant and never blocks UI clicks on JSON decode/sort.
        // Day detail stays lazy and loads through DayDetailView + DayDetailLoadCache
        // only when a bar is clicked; no eager days.json decode blocks startup.
        statisticsPreloadTask = Task { [weak self] in
            async let statsTask = StatisticsArchive.loadPrepared(beside: sourcePath)
            async let songsTask = SongsArchive.loadPrepared(beside: sourcePath)
            let songsResult = await songsTask
            guard !Task.isCancelled else { return }
            let songsData: SongExplorerPreparedData?
            if case .loaded(let prepared) = songsResult {
                songsData = prepared
            } else {
                songsData = nil
            }
            let scopeIndex = songsData.map { HomeMetricsBuilder.buildSongScopeIndex(from: $0.archive) } ?? [:]
            await MainActor.run {
                guard let self else { return }
                self.homeSongsArchive = songsData?.archive
                self.homeSongScopeIndex = scopeIndex
                self.homeRankings.load(songsData?.archive)
                self.updateHomeMetrics(for: self.store.snapshot, scope: self.currentHomeSongScope(for: self.store.snapshot))
                if let existingSongs = self.songsView, let songsData, existingSongs.explorer.archive == nil {
                    existingSongs.explorer.applyPrepared(songsData)
                }
            }
            let stats = await statsTask
            guard !Task.isCancelled, let self else { return }
            self.homeStatsArchive = stats
            self.updateHomeMetrics(for: self.store.snapshot, scope: self.currentHomeSongScope(for: self.store.snapshot))
            self.sectionLoader.recordPreloadedStatistics(stats, songsData: songsData)
            self.prefetchTopArtwork(stats: stats, songsData: songsData)
            // Warm the detail index in the background so opening the inspector sidebar is instant.
            Task.detached(priority: .utility) { [store = self.store] in
                guard !Task.isCancelled else { return }
                _ = await MusicDetailIndexCache.shared.load(store: store, beside: sourcePath)
            }
        }
    }

    func prefetchTopArtwork(stats: StatisticsArchive?, songsData: SongExplorerPreparedData?) {
        guard let covers, covers.canFetchRemotely, let songs = songsData?.archive.songs, !songs.isEmpty else {
            return
        }
        var catalogIDs: [String] = []
        var seen = Set<String>()
        func addID(_ raw: String?) {
            guard let id = AppleArtworkFetcher.validatedCatalogID(raw), seen.insert(id).inserted else { return }
            catalogIDs.append(id)
        }

        // Top 10 songs by all-time plays
        for song in songs.sorted(by: { $0.totalPlays > $1.totalPlays }).prefix(10) {
            addID(song.id)
        }

        // Top 5 artists' top songs (from Statistics "all" period, falling back to Songs totals)
        if let allPeriod = stats?.periods.first(where: { $0.key == "all" }) ?? stats?.periods.first {
            for artist in allPeriod.artists.prefix(5) {
                let target = artist.name.lowercased()
                if let match = songs
                    .filter({ ($0.displayArtist ?? "").lowercased() == target })
                    .max(by: { $0.totalPlays < $1.totalPlays }) {
                    addID(match.id)
                }
            }
        }
        // Also warm top 5 songs by total listening time (covers albums heavily played)
        for song in songs.sorted(by: { $0.totalMilliseconds > $1.totalMilliseconds }).prefix(5) {
            addID(song.id)
        }

        guard !catalogIDs.isEmpty else { return }
        let idsToFetch = catalogIDs
        Task.detached(priority: .utility) { [weak covers] in
            guard let covers else { return }
            for id in idsToFetch {
                guard !Task.isCancelled else { return }
                _ = await covers.fetchRemoteImage(catalogID: id)
            }
        }
    }

    func show(section: HistorySection) {
        defer { updateHistoryButtons() }
        let previousSection = currentSection
        if section != .replay { (replayView as? ReplayView)?.pausePlayback() }
        let sectionChanged = previousSection != section
        if sectionChanged { recordSectionDeparture() }
        clearPendingSectionFocus()
        if section != .songs {
            pendingSongsAction = nil
            pendingSongsVisitRestore = nil
        }
        if sectionChanged || musicDetailCoordinator.isVisible {
            musicDetailCoordinator.dismiss(restoreFocus: false)
        }
        captureOverviewContextIfNeeded()
        currentSection = section
        if previousSection == .statistics && section != .statistics {
            statisticsView?.cancelPendingLoads()
        }
        if previousSection == .songs && section != .songs {
            songsView?.cancelPendingLoads()
        }
        if previousSection == .replay && section != .replay {
            pendingReplayPeriod = nil
        }
        if (section != .overview && section != .years), let window {
            window.makeFirstResponder(nil)
        }
        let showDashboard = (section == .overview || section == .years)
        // Settle every host before changing visibility so old animations never
        // keep running against hidden views or leave alpha below 1.
        for host in [scrollView, erasHost, insightsHost, replayHost, statisticsHost, songsHost, discoveryHost, libraryHost, artistsHost, albumsHost] {
            Motion.settle(host)
        }
        setDashboardVisible(showDashboard)
        setHost(erasHost, visible: section == .eras)
        setHost(insightsHost, visible: section == .insights)
        setHost(replayHost, visible: section == .replay)
        setHost(statisticsHost, visible: section == .statistics)
        setHost(songsHost, visible: section == .songs)
        setHost(discoveryHost, visible: section == .discovery)
        setHost(libraryHost, visible: section == .library)
        setHost(artistsHost, visible: section == .artists)
        setHost(albumsHost, visible: section == .albums)

        switch section {
        case .overview, .years:
            if section == .years && calendarNeedsRefresh {
                calendarNeedsRefresh = false
                render(store.snapshot)
            }
            if sectionChanged { reveal(scrollView) } else { Motion.settle(scrollView) }
        case .eras:
            loadErasView()
            if sectionChanged { reveal(erasHost) } else { Motion.settle(erasHost) }
            if let timeline = erasView?.timeline {
                window?.makeFirstResponder(timeline)
            } else if loadingSections.contains(.eras) {
                recordPendingSectionFocus(for: .eras)
            }
        case .insights:
            loadInsightsView()
            if sectionChanged { reveal(insightsHost) } else { Motion.settle(insightsHost) }
        case .replay:
            loadReplayView()
            if sectionChanged { reveal(replayHost) } else { Motion.settle(replayHost) }
            if let replay = replayView as? ReplayView {
                window?.makeFirstResponder(replay)
            } else if loadingSections.contains(.replay) {
                recordPendingSectionFocus(for: .replay)
            }
        case .statistics:
            loadStatisticsView()
            if sectionChanged { reveal(statisticsHost) } else { Motion.settle(statisticsHost) }
        case .songs:
            loadSongsView()
            if sectionChanged { reveal(songsHost) } else { Motion.settle(songsHost) }
        case .discovery:
            loadDiscoveryView()
            if sectionChanged { reveal(discoveryHost) } else { Motion.settle(discoveryHost) }
        case .library:
            loadLibraryView()
            if sectionChanged { reveal(libraryHost) } else { Motion.settle(libraryHost) }
        case .artists:
            loadArtistsView()
            if sectionChanged { reveal(artistsHost) } else { Motion.settle(artistsHost) }
        case .albums:
            loadAlbumsView()
            if sectionChanged { reveal(albumsHost) } else { Motion.settle(albumsHost) }
        }
        if sectionChanged {
            saveSessionState()
        }
    }

    func reveal(_ view: NSView?) {
        guard let view else { return }
        Motion.settle(view)
        Motion.pulse(
            view,
            from: Motion.softFadeFrom,
            duration: Motion.quick,
            curve: .enter,
            reduceMotion: AppSettings.shared.shouldReduceMotion()
        )
    }

    func pin(_ child: NSView, to host: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(child)
        let constraints = [
            child.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            child.topAnchor.constraint(equalTo: host.topAnchor),
            child.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ]
        if let previous = sectionHostConstraints[ObjectIdentifier(host)] {
            NSLayoutConstraint.deactivate(previous)
        }
        sectionHostConstraints[ObjectIdentifier(host)] = constraints
        if !host.isHidden {
            NSLayoutConstraint.activate(constraints)
        }
    }

    func setDashboardVisible(_ visible: Bool) {
        let isHome = currentSection == .overview
        utilityBar.isHidden = !visible || isHome
        utilityBarHeightConstraint?.constant = isHome ? 0 : 48
        scrollView.isHidden = !visible
        if visible {
            applyHomeOrCalendarChrome()
            updateHomeResponsiveSpacing()
        }
        guard !dashboardConstraints.isEmpty else { return }
        let active = dashboardConstraints.contains { $0.isActive }
        if visible && !active {
            NSLayoutConstraint.activate(dashboardConstraints)
        } else if !visible && active {
            NSLayoutConstraint.deactivate(dashboardConstraints)
        }
    }

    /// Hidden section hosts must not contribute their child view's minimum
    /// width to the window. Only the active section's pin constraints stay
    /// active; cached hidden views keep their state without participating in
    /// layout until revisited.
    func setHost(_ host: NSView?, visible: Bool) {
        guard let host else { return }
        host.isHidden = !visible
        let key = ObjectIdentifier(host)
        let constraints = sectionHostConstraints[key] ?? []
        guard !constraints.isEmpty else { return }
        if visible {
            let valid = constraints.filter {
                guard let first = $0.firstItem as? NSView, let second = $0.secondItem as? NSView else { return false }
                if first === host { return second.superview === host }
                if second === host { return first.superview === host }
                return first.isDescendant(of: host) && second.isDescendant(of: host)
            }
            if valid.count != constraints.count {
                NSLayoutConstraint.deactivate(constraints)
                sectionHostConstraints[key] = valid.isEmpty ? nil : valid
            }
            guard !valid.isEmpty, !valid.contains(where: { $0.isActive }) else { return }
            NSLayoutConstraint.activate(valid)
        } else if constraints.contains(where: { $0.isActive }) {
            NSLayoutConstraint.deactivate(constraints)
        }
    }

    func makeEraPeriod(for era: ListeningErasReport.Era) -> ListeningPeriod? {
        let lo = max(store.allTimeStartDayNumber, era.start.dayNumber)
        let hi = min(store.endDayNumber, era.end.dayNumber)
        guard lo <= hi else { return nil }
        return ListeningPeriod(
            kind: .era,
            title: era.title,
            days: lo...hi,
            note: era.confidenceTitle
        )
    }

    private func clearPendingSectionFocus() {
        pendingFocusSection = nil; pendingFocusBaseline = nil; pendingFocusSourcePath = nil
    }
    private func recordPendingSectionFocus(for section: HistorySection) {
        pendingFocusSection = section
        pendingFocusBaseline = window?.firstResponder
        pendingFocusSourcePath = store.sourcePath
        pendingFocusGeneration = sectionLoadGenerations[section, default: 0]
    }
    private func applyPendingSectionFocus(to target: NSView, section: HistorySection) {
        guard pendingFocusSection == section else { return }
        let baseline = pendingFocusBaseline === window ? nil : pendingFocusBaseline
        let sourcePath = pendingFocusSourcePath, generation = pendingFocusGeneration
        clearPendingSectionFocus()
        guard currentSection == section, let window, store.sourcePath == sourcePath,
              generation == sectionLoadGenerations[section, default: 0] else { return }
        let current = window.firstResponder === window ? nil : window.firstResponder
        if window.firstResponder === target { return }
        guard current === baseline else { return }
        window.makeFirstResponder(target)
    }
    func cancelSectionLoads() {
        clearPendingSectionFocus()
        pendingReplayPeriod = nil
        for section in [HistorySection.eras, .replay, .insights] {
            sectionLoadGenerations[section, default: 0] &+= 1
            sectionLoadTasks.removeValue(forKey: section)?.cancel(); loadingSections.remove(section)
        }
    }
    private func startSectionLoad<Value>(_ section: HistorySection, host: NSView, title: String, sourcePath: String?,
        fetch: @escaping @MainActor () async -> Value, mount: @escaping @MainActor (Value) -> Void) {
        cancelSectionLoads()
        let generation = sectionLoadGenerations[section, default: 0]
        loadingSections.insert(section); showSectionLoadingState(in: host, title: title)
        sectionLoadTasks[section] = Task { @MainActor [weak self] in
            let value = await fetch()
            guard !Task.isCancelled, let self, self.sectionLoadGenerations[section] == generation else { return }
            self.sectionLoadTasks.removeValue(forKey: section); self.loadingSections.remove(section)
            guard self.currentSection == section, self.store.sourcePath == sourcePath,
                  !self.usesSynchronousStatisticsCapture else { return }
            mount(value)
        }
    }
    private func mountErasView(_ loaded: ListeningErasReport?, siblingUnreadable: Bool, needsRetry: Bool, host: NSView) {
        for view in host.subviews { view.removeFromSuperview() }
        let report = loaded ?? ListeningErasReport(eras: [], gaps: [], suppressedBlocks: [],
            observedWeeks: nil, supportedWeeks: nil, unsupportedWeeks: nil)
        let view = ListeningErasView(report: report, siblingUnreadable: siblingUnreadable)
        view.onSelectEra = { [weak self] era in
            guard let self, let period = self.makeEraPeriod(for: era) else { return }
            self.store.selectPeriod(period); self.render(self.store.snapshot)
        }
        view.onOpenArtist = { [weak self] route in
            self?.openMusicDetail(route)
        }
        pin(view, to: host); erasView = needsRetry ? nil : view
        applyPendingSectionFocus(to: view.timeline, section: .eras)
    }
    private func mountInsightsView(_ load: ErasReplayCache.ReplayLoad, needsRetry: Bool, host: NSView) {
        for view in host.subviews { view.removeFromSuperview() }
        let view = InsightsView(
            archive: load.archive,
            insights: load.insights,
            sourcePath: store.sourcePath,
            insightsReadable: load.insightsReadable
        )
        view.onOpenReplay = { [weak self] key in self?.openReplay(period: key) }
        view.onOpenStatistics = { [weak self] in self?.navigation.select(.statistics) }
        view.onOpenArtist = { [weak self] route in self?.openMusicDetail(route) }
        pin(view, to: host); insightsView = view; insightsNeedsRetry = needsRetry
    }
    private func mountReplayView(_ archive: ReplayArchive, insights: [ListeningInsight], initial: String?, needsRetry: Bool, host: NSView) {
        for view in host.subviews { view.removeFromSuperview() }
        let view = ReplayView(archive: archive, insights: insights, initialPeriod: initial, sourcePath: store.sourcePath)
        view.onOpenDetail = { [weak self] route in self?.openMusicDetail(route) }
        view.reduceMotionOverride = AppSettings.shared.replayReduceMotionOverride
        pin(view, to: host); replayView = needsRetry ? nil : view; activeReplayInitialPeriod = initial
        applyPendingSectionFocus(to: view, section: .replay)
    }
    private func mountReplayMissingState(sourcePath: String?, host: NSView) {
        if pendingFocusSection == .replay { clearPendingSectionFocus() }
        for view in host.subviews { view.removeFromSuperview() }
        let unreadable = HandoffContract.siblingExists("replay.json", beside: sourcePath)
        let title = unreadable ? "Replay archive could not be read" : "Replay archive not found"
        let message = unreadable
            ? "replay.json beside dashboard.json could not be read as schema version 1. Rebuild the archive from the repository root:"
            : "Build the historical Replay archive beside dashboard.json. Run this from the repository root:"
        pin(InsightMissingStateView(title: title, message: message, symbolName: "play.circle", style: .ink), to: host)
        replayView = nil; activeReplayInitialPeriod = nil
    }
    func loadErasView() {
        guard let host = erasHost else { return }
        if let existing = erasView, existing.superview === host { return }
        let expected = store.computeTotalMilliseconds(for: .allTime)
        if !usesSynchronousStatisticsCapture {
            let sourcePath = store.sourcePath
            if let cached = sectionLoader.cachedErasReport(sourcePath: sourcePath, expectedRecordedMilliseconds: expected) {
                cancelSectionLoads(); mountErasView(cached, siblingUnreadable: false, needsRetry: false, host: host); return
            }
            guard sectionLoadTasks[.eras] == nil else { return }
            erasView = nil
            startSectionLoad(.eras, host: host, title: "Loading Listening eras…", sourcePath: sourcePath, fetch: { [loader = sectionLoader] in
                await loader.loadErasReport(sourcePath: sourcePath, expectedRecordedMilliseconds: expected)
            }, mount: { [weak self] report in
                self?.mountErasView(report, siblingUnreadable: report == nil && HandoffContract.siblingExists("eras.json", beside: sourcePath), needsRetry: report == nil, host: host)
            })
            return
        }
        cancelSectionLoads()
        for view in host.subviews { view.removeFromSuperview() }
        let cachedErasReport = sectionLoader.erasReport(
            sourcePath: store.sourcePath,
            expectedRecordedMilliseconds: expected
        )
        let report = cachedErasReport ?? ListeningErasReport(
            eras: [], gaps: [], suppressedBlocks: [],
            observedWeeks: nil, supportedWeeks: nil, unsupportedWeeks: nil
        )
        let view = ListeningErasView(
            report: report,
            siblingUnreadable: cachedErasReport == nil && HandoffContract.siblingExists("eras.json", beside: store.sourcePath)
        )
        view.onSelectEra = { [weak self] era in
            guard let self, let period = self.makeEraPeriod(for: era) else { return }
            self.store.selectPeriod(period)
            self.render(self.store.snapshot)
        }
        view.onOpenArtist = { [weak self] route in
            self?.openMusicDetail(route)
        }
        pin(view, to: host)
        erasView = view
    }

    func replaySources() -> (ReplayArchive?, [ListeningInsight]) {
        sectionLoader.replaySources(sourcePath: store.sourcePath)
    }

    func loadInsightsView() {
        guard let host = insightsHost else { return }
        // Reuse the cached InsightsView so its selected period survives section switches.
        if let existing = insightsView, existing.superview === host, !insightsNeedsRetry { return }
        if !usesSynchronousStatisticsCapture {
            let sourcePath = store.sourcePath
            if let cached = sectionLoader.cachedReplayLoad(sourcePath: sourcePath) {
                cancelSectionLoads(); mountInsightsView(cached, needsRetry: false, host: host); return
            }
            guard sectionLoadTasks[.insights] == nil else { return }
            insightsView = nil; insightsNeedsRetry = false
            startSectionLoad(.insights, host: host, title: "Loading Insights…", sourcePath: sourcePath, fetch: { [loader = sectionLoader] in
                await loader.loadReplayLoad(sourcePath: sourcePath)
            }, mount: { [weak self] result in
                guard let self else { return }
                let full = self.sectionLoader.cachedReplayLoad(sourcePath: sourcePath) != nil
                self.mountInsightsView(result, needsRetry: !full, host: host)
            })
            return
        }
        cancelSectionLoads(); insightsNeedsRetry = false
        for view in host.subviews { view.removeFromSuperview() }
        let load = sectionLoader.replayLoad(sourcePath: store.sourcePath)
        let view = InsightsView(
            archive: load.archive,
            insights: load.insights,
            sourcePath: store.sourcePath,
            insightsReadable: load.insightsReadable
        )
        view.onOpenReplay = { [weak self] key in
            self?.openReplay(period: key)
        }
        view.onOpenStatistics = { [weak self] in
            self?.navigation.select(.statistics)
        }
        pin(view, to: host)
        insightsView = view
    }

    func loadReplayView() {
        guard let host = replayHost else { return }
        let requested = pendingReplayPeriod
        pendingReplayPeriod = nil

        // Reuse the cached Replay deck so its period/chapter state survives section
        // switches. An explicit period request (from an insight card) still jumps
        // to that period on the cached instance.
        if let existing = replayView as? ReplayView, existing.superview === host {
            let initial = requested.flatMap { key in
                existing.archive.periods.contains(where: { $0.key == key }) ? key : nil
            }
            if let initial {
                existing.selectPeriod(initial, animated: false)
            }
            activeReplayInitialPeriod = initial
            existing.needsLayout = true
            existing.layoutSubtreeIfNeeded()
            return
        }
        if !usesSynchronousStatisticsCapture {
            let sourcePath = store.sourcePath
            if let cached = sectionLoader.cachedReplaySources(sourcePath: sourcePath), let archive = cached.0 {
                cancelSectionLoads()
                let initial = requested.flatMap { key in archive.periods.contains(where: { $0.key == key }) ? key : nil }
                mountReplayView(archive, insights: cached.1, initial: initial, needsRetry: false, host: host); return
            }
            if sectionLoadTasks[.replay] != nil { pendingReplayPeriod = requested ?? pendingReplayPeriod; return }
            replayView = nil; activeReplayInitialPeriod = nil
            startSectionLoad(.replay, host: host, title: "Loading Replay…", sourcePath: sourcePath, fetch: { [loader = sectionLoader] in
                await loader.loadReplaySources(sourcePath: sourcePath)
            }, mount: { [weak self] result in
                guard let self else { return }
                let latest = self.pendingReplayPeriod ?? requested
                self.pendingReplayPeriod = nil; self.replayView = nil; self.activeReplayInitialPeriod = nil
                guard let archive = result.0 else { self.mountReplayMissingState(sourcePath: sourcePath, host: host); return }
                let initial = latest.flatMap { key in archive.periods.contains(where: { $0.key == key }) ? key : nil }
                let full = self.sectionLoader.cachedReplaySources(sourcePath: sourcePath) != nil
                self.mountReplayView(archive, insights: result.1, initial: initial, needsRetry: !full, host: host)
            })
            return
        }
        cancelSectionLoads()
        for view in host.subviews { view.removeFromSuperview() }
        replayView = nil
        activeReplayInitialPeriod = nil
        let (archive, insights) = replaySources()
        guard let archive else {
            let unreadable = HandoffContract.siblingExists("replay.json", beside: store.sourcePath)
            let missing = InsightMissingStateView(
                title: unreadable ? "Replay archive could not be read" : "Replay archive not found",
                message: unreadable
                    ? "replay.json beside dashboard.json could not be read as schema version 1. Rebuild the archive from the repository root:"
                    : "Build the historical Replay archive beside dashboard.json. Run this from the repository root:",
                symbolName: "play.circle",
                style: .ink
            )
            pin(missing, to: host)
            return
        }
        let initial = requested.flatMap { key in
            archive.periods.contains(where: { $0.key == key }) ? key : nil
        }
        let view = ReplayView(archive: archive, insights: insights, initialPeriod: initial, sourcePath: store.sourcePath)
        view.onOpenDetail = { [weak self] route in self?.openMusicDetail(route) }
        view.reduceMotionOverride = AppSettings.shared.replayReduceMotionOverride
        pin(view, to: host)
        replayView = view
        activeReplayInitialPeriod = initial
    }

    func loadStatisticsView() {
        guard let host = statisticsHost else { return }
        // Reuse cached StatisticsView to eliminate repeat JSON decoding, sorting,
        // and view recreation when switching back to Statistics.
        if let existing = statisticsView, existing.superview === host { return }
        for view in host.subviews { view.removeFromSuperview() }
        let archive = sectionLoader.statisticsArchive(sourcePath: store.sourcePath)
        let view = StatisticsView(archive: archive, sourcePath: store.sourcePath)
        view.onOpenDetail = { [weak self] route in
            self?.openMusicDetail(route)
        }
        pin(view, to: host)
        statisticsView = view
    }

    func loadSongsView() {
        guard let host = songsHost else { return }
        // Reuse the cached Songs destination so search, sort, and selected song
        // survive section switches without rebuilding.
        if let existing = songsView, existing.superview === host {
            existing.explorer.onArchiveUpdated = { [weak self] archive in
                guard archive != nil else { return }
                self?.applyPendingSongsActionIfReady()
            }
            if existing.explorer.archive == nil {
                if let songsData = sectionLoader.preloadedSongsData {
                    existing.explorer.applyPrepared(songsData)
                } else if !usesSynchronousStatisticsCapture {
                    existing.explorer.startAsyncLoad()
                }
            }
            applyPendingSongsActionIfReady()
            return
        }
        for view in host.subviews { view.removeFromSuperview() }
        let view: SongsView
        if usesSynchronousStatisticsCapture {
            view = SongsView(archive: SongsArchive.load(beside: store.sourcePath), sourcePath: store.sourcePath)
        } else {
            view = SongsView(
                prepared: sectionLoader.preloadedSongsData,
                sourcePath: store.sourcePath,
                loadAsync: sectionLoader.preloadedSongsData == nil
            )
        }
        view.explorer.onArchiveUpdated = { [weak self] archive in
            guard archive != nil else { return }
            self?.applyPendingSongsActionIfReady()
        }
        view.onOpenSongDetail = { [weak self] route, origin in
            self?.openMusicDetail(route, origin: origin)
        }
        pin(view, to: host)
        songsView = view
        applyPendingSongsActionIfReady()
    }

    func loadDiscoveryView() {
        guard let host = discoveryHost else { return }
        // Reuse the cached DiscoveryView so search query, grouping expansion and
        // selected seed survive section switches without rebuilding.
        if let existing = discoveryView, existing.superview === host { return }
        let sourcePath = store.sourcePath
        if !usesSynchronousStatisticsCapture, sourcePath != nil,
           !sectionLoader.hasLoadedDiscovery(sourcePath: sourcePath) {
            guard discoveryLoadTask == nil else { return }
            discoveryLoadState = .loading
            showDiscoveryLoadingState(in: host)
            discoveryLoadGeneration &+= 1
            let generation = discoveryLoadGeneration
            discoveryLoadTask = Task { [weak self, loader = sectionLoader] in
                let archive = await loader.loadDiscoveryArchive(sourcePath: sourcePath)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.discoveryLoadGeneration == generation else { return }
                    self.discoveryLoadTask = nil
                    guard !self.usesSynchronousStatisticsCapture,
                          self.store.sourcePath == sourcePath else { return }
                    self.discoveryLoadState = archive == nil ? .unavailable : .loaded
                    guard self.currentSection == .discovery else { return }
                    self.loadDiscoveryView()
                }
            }
            return
        }
        discoveryLoadTask?.cancel()
        discoveryLoadTask = nil
        discoveryLoadGeneration &+= 1
        for view in host.subviews { view.removeFromSuperview() }
        let cachedDiscoveryArchive: DiscoveryArchive?
        if sourcePath == nil {
            cachedDiscoveryArchive = nil
        } else if usesSynchronousStatisticsCapture {
            cachedDiscoveryArchive = sectionLoader.synchronousDiscoveryArchive(sourcePath: sourcePath)
        } else {
            cachedDiscoveryArchive = sectionLoader.cachedDiscoveryArchive(sourcePath: sourcePath)
        }
        discoveryLoadState = cachedDiscoveryArchive == nil ? .unavailable : .loaded
        let view: DiscoveryView
        if usesSynchronousStatisticsCapture {
            view = DiscoveryView(
                snapshotPath: sourcePath,
                dashboardEndDate: store.endDate.isoString,
                preloadedArchive: cachedDiscoveryArchive,
                hasPreloadedArchive: true,
                preloadedSongs: SongsArchive.load(beside: sourcePath),
                hasPreloadedSongs: true
            )
        } else {
            view = DiscoveryView(
                snapshotPath: sourcePath,
                dashboardEndDate: store.endDate.isoString,
                preloadedArchive: cachedDiscoveryArchive,
                hasPreloadedArchive: true,
                preloadedSongs: sectionLoader.preloadedSongsData?.archive,
                hasPreloadedSongs: sectionLoader.preloadedSongsData != nil
            )
        }
        view.onOpenDetail = { [weak self] route in
            self?.openMusicDetail(route)
        }
        pin(view, to: host)
        discoveryView = view
    }

    func showDiscoveryLoadingState(in host: NSView) {
        showSectionLoadingState(in: host, title: "Loading Discovery…")
    }
    private func showSectionLoadingState(in host: NSView, title: String) {
        for view in host.subviews { view.removeFromSuperview() }
        let label = NSTextField(labelWithString: title)
        label.font = FontSupport.system(size: 13, weight: .medium)
        label.textColor = Theme.textSecondary
        label.setAccessibilityLabel(title)
        label.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: host.centerYAnchor)
        ])
    }

    func loadLibraryView() {
        guard let host = libraryHost else { return }
        // Reuse the cached Library view (including an honest missing state) on re-entry.
        if let existing = libraryView, existing.superview === host {
            return
        }
        for view in host.subviews { view.removeFromSuperview() }
        let view = LibraryInsightsView(snapshotPath: store.sourcePath)
        view.onOpenArtistDetail = { [weak self] name in
            self?.openArtistDetail(name)
        }
        pin(view, to: host)
        libraryView = view
    }

    func loadArtistsView() {
        guard let host = artistsHost else { return }
        if let existing = artistsView, existing.superview === host { return }
        artistsLoadTask?.cancel()
        artistsLoadGeneration &+= 1
        let generation = artistsLoadGeneration
        for view in host.subviews { view.removeFromSuperview() }
        let view = ArtistsBrowseView()
        view.covers = covers
        view.onOpenArtist = { [weak self] route in
            self?.musicDetailCoordinator.open(route)
        }
        pin(view, to: host)
        artistsView = view
        let store = self.store
        let path = store.sourcePath
        artistsLoadTask = Task { [weak self, weak view] in
            async let result = MusicDetailIndexCache.shared.load(store: store, beside: path)
            let preview = await Task.detached(priority: .userInitiated) {
                MusicArtistBrowseEntry.preview(from: store)
            }.value
            guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
            view?.store.setItems(preview)
            guard case .loaded(let index) = await result else {
                guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
                view?.store.previewOnly = true
                self?.artistsLoadTask = nil
                return
            }
            let entries = await Task.detached(priority: .userInitiated) { index.artistBrowseEntries }.value
            guard !Task.isCancelled, self?.artistsLoadGeneration == generation else { return }
            self?.artistsLoadTask = nil
            view?.configure(index: index, artists: entries)
        }
    }

    func loadAlbumsView() {
        guard let host = albumsHost else { return }
        if let existing = albumsView, existing.superview === host { return }
        albumsLoadTask?.cancel()
        albumsLoadGeneration &+= 1
        let generation = albumsLoadGeneration
        for view in host.subviews { view.removeFromSuperview() }
        let view = AlbumsBrowseView()
        view.covers = covers
        view.onOpenAlbum = { [weak self] route in
            self?.musicDetailCoordinator.open(route)
        }
        pin(view, to: host)
        albumsView = view
        let store = self.store
        let path = store.sourcePath
        albumsLoadTask = Task { [weak self, weak view] in
            let result = await MusicDetailIndexCache.shared.load(store: store, beside: path)
            guard !Task.isCancelled else { return }
            guard case .loaded(let index) = result else { return }
            await MainActor.run {
                guard let self, self.albumsLoadGeneration == generation else { return }
                self.albumsLoadTask = nil
                view?.configure(index: index)
            }
        }
    }
}
