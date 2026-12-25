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
        resetButton.toolTip = available
            ? "Reset to 30 days and all artists (⌘0)"
            : "Already at default 30 days and all artists"
        resetButton.setAccessibilityHelp(available
            ? "Reset the time range, artist filter, and selected day to defaults."
            : "Nothing to reset. Already showing 30 days, all artists, with no day selected.")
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

        let topDateTitle: String
        if let period = store.period {
            topDateTitle = period.title
        } else if s.range == .allTime {
            topDateTitle = "All Time"
        } else {
            topDateTitle = s.dateSpanLabel
        }
        unifiedTopBar?.updateDate(title: topDateTitle, activeTag: store.period?.startYear ?? s.range.rawValue)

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

        // Editorial Hero Total
        let heroEyebrow: String?
        if let artist = s.selectedArtist {
            heroEyebrow = s.selectedArtistIsUnknown ? "UNASSIGNED TIME" : artist.uppercased()
        } else if let period = store.period {
            switch period.kind {
            case .year:
                heroEyebrow = period.title
            case .month:
                heroEyebrow = period.title.uppercased()
            case .era:
                heroEyebrow = "\(period.title.uppercased()) · EXPLORATORY"
            }
        } else {
            heroEyebrow = nil
        }
        let totalFootnote = s.selectedArtist != nil
            ? "\(FormatSupport.formatPercent(s.selectedArtistShareOfWindow)) of listening time"
            : "across \(FormatSupport.groupedInteger(s.dayCount)) \(s.dayCount == 1 ? "day" : "days")"
        heroTotal.update(
            eyebrow: heroEyebrow,
            value: FormatSupport.formatDuration(milliseconds: s.totalMilliseconds),
            footnote: totalFootnote
        )
        let coverage = "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds))\nPlay Activity through \(store.endDate.isoString). This provisional total adds recorded playback durations. Replay uses Daily Tracks, which can cover different dates and excludes Apple radio stations."
        heroTotal.valueLabel.toolTip = "\(heroTotal.valueLabel.stringValue)\n\(coverage)"
        heroTotal.valueLabel.setAccessibilityHelp(coverage)

        // Quiet inline supporting metrics
        let artistsFootnote: String = {
            if s.selectedArtistIsUnknown {
                return "Unassigned bucket"
            }
            if let genre = s.selectedArtistGenre, let rank = s.selectedArtistRank {
                return "\(genre) · #\(rank) of \(s.totalRankedArtistCount)"
            }
            return "\(FormatSupport.groupedInteger(s.windowGenreCount)) \(s.windowGenreCount == 1 ? "genre" : "genres")"
        }()
        metricArtists.update(
            value: FormatSupport.groupedInteger(s.uniqueArtistsCount),
            suffix: s.selectedArtist != nil ? "of \(s.windowUniqueArtistsCount)" : nil,
            footnote: artistsFootnote
        )

        metricAverage.update(
            value: FormatSupport.formatDuration(milliseconds: Int64(s.dailyAverageMilliseconds.rounded())),
            suffix: "/ day",
            footnote: "\(FormatSupport.groupedInteger(s.activeDaysCount)) active \(s.activeDaysCount == 1 ? "day" : "days")"
        )

        if let peak = s.peakDay, peak.milliseconds > 0 {
            let peakLabel = s.range.isAllTime
                ? "\(peak.shortLabel), \(String(peak.isoDay.prefix(4)))"
                : peak.shortLabel
            metricPeak.update(value: peakLabel, footnote: FormatSupport.formatDuration(milliseconds: peak.milliseconds))
            if peak.milliseconds > 86_400_000 {
                metricPeak.valueLabel.toolTip = "Recorded durations exceed 24 hours. Playback records can overlap."
            } else {
                metricPeak.valueLabel.toolTip = peakLabel
            }
        } else {
            metricPeak.update(value: "—", footnote: "No time in range")
        }

        // Expressive Metal Bar Chart
        let chartBaseTitle = "\(s.chartGranularity.titleAdjective) listening"
        let chartTitle = s.selectedArtist.map { "\(chartBaseTitle) · \($0)" } ?? chartBaseTitle
        if chartTitleLabel.stringValue != chartTitle { chartTitleLabel.stringValue = chartTitle }
        let chartSubtitle: String
        switch s.chartGranularity {
        case .day:
            chartSubtitle = "Click a day for details"
        case .month:
            chartSubtitle = "Click a month to explore"
        case .year:
            chartSubtitle = "Click a year to explore"
        }
        if chartSubtitleLabel.stringValue != chartSubtitle { chartSubtitleLabel.stringValue = chartSubtitle }
        if let parent = periodNavigation.drilledParentPeriod {
            periodBackButton.title = "← \(parent.title)"
            periodBackButton.setAccessibilityLabel("Back to \(parent.title)")
            periodBackButton.isHidden = false
        } else if periodNavigation.drilledFromOverview {
            let origin = periodNavigation.overviewContext.range == .allTime ? "All time" : "Home"
            periodBackButton.title = "← \(origin)"
            periodBackButton.setAccessibilityLabel(origin == "All time" ? "Back to all time" : "Back to Home")
            periodBackButton.isHidden = false
        } else {
            periodBackButton.isHidden = true
        }
        updateYearCalendar(for: s)
        let avgRounded = FormatSupport.roundedMinutes(milliseconds: s.chartAverageMinutes * 60_000.0)
        let avgText = s.chartGranularity == .day
            ? "Avg \(FormatSupport.formatDuration(minutes: avgRounded))"
            : "Avg \(FormatSupport.formatDuration(minutes: avgRounded)) / \(s.chartGranularity.noun)"
        if avgLegendLabel.stringValue != avgText { avgLegendLabel.stringValue = avgText }
        barChartView.update(
            series: s.chartBuckets,
            range: s.range,
            granularity: s.chartGranularity,
            selectedArtist: s.selectedArtist,
            dailyAverage: s.chartAverageMinutes,
            yAxisUpperBound: s.yAxisUpperBound
        )
        // Preserve open day drilldown only when still on a daily chart containing that date.
        if s.chartGranularity == .day,
           let selected = selectedDayISO,
           s.chartBuckets.contains(where: { $0.key == selected }) {
            barChartView.setSelectedKey(selected, notify: false)
        } else if selectedDayISO != nil {
            selectedDayISO = nil
            barChartView.setSelectedIndex(nil, notify: false)
        }
        updateDayDetail(for: s)
        updateResetControlState()

        // Only calendar periods can be ranked from the monthly song archive.
        let isHome = currentSection == .overview
        let effectivePeriod = effectiveHomePeriod(for: s)
        let scope = currentHomeSongScope(for: s, effectivePeriod: effectivePeriod)
        applyHomeOrCalendarChrome()
        updateHomeResponsiveSpacing()
        updateHomeMetrics(for: s, scope: scope)
        homeChartsPair.update(snapshot: s, period: effectivePeriod, selectedDayISO: selectedDayISO)
        if isHome {
            homeRhythm.isHidden = true
        } else {
            homeRhythm.update(s, period: store.period)
        }
        homeRankings.configure(scope: scope, snapshot: s, catalog: artworkCatalog, covers: covers, alwaysShow: isHome)
        breakdownSection.isHidden = isHome ? !homeRankings.showsBreakdown : false
        topographySection.isHidden = isHome || !hasTopographyData

        // Ranked Artists
        let artistsSubtitle: String
        if s.selectedArtistIsUnknown {
            artistsSubtitle = "Filtered to unassigned time"
        } else if s.selectedArtist != nil {
            artistsSubtitle = s.pinnedSelectedArtist
                ? "Top \(s.maxVisibleArtists) of \(s.totalRankedArtistCount) + selected"
                : "Filtered"
        } else if s.totalRankedArtistCount > s.maxVisibleArtists {
            artistsSubtitle = "Top \(s.maxVisibleArtists) of \(s.totalRankedArtistCount)"
        } else {
            artistsSubtitle = "Click to filter"
        }
        if artistsSubtitleLabel.stringValue != artistsSubtitle {
            artistsSubtitleLabel.stringValue = artistsSubtitle
            artistsSubtitleLabel.toolTip = artistsSubtitle
        }
        showAllButton.isHidden = (s.selectedArtist == nil)

        let visibleArtists = s.visibleArtists
        while artistRowViews.count < visibleArtists.count {
            let row = ArtistRowControl()
            artistsListStack.addArrangedSubview(row)
            artistRowViews.append(row)
        }
        let maxArtistMs = max(s.maxArtistMilliseconds, 1)
        let catalog = artworkCatalog
        let covers = self.covers
        for (i, row) in artistRowViews.enumerated() {
            if i < visibleArtists.count {
                let artist = visibleArtists[i]
                row.isHidden = false
                row.configure(
                    artist: artist,
                    ratio: Double(artist.milliseconds) / Double(maxArtistMs),
                    isSelected: s.selectedArtistIndex == artist.index,
                    hasAnySelection: s.selectedArtistIndex != nil,
                    covers: covers,
                    representativeSong: catalog?.resolve(title: nil, artist: artist.name),
                    showsMonogramAvatar: true
                ) { [weak self] clickedIndex in
                    self?.toggleArtist(index: clickedIndex)
                }
            } else {
                row.isHidden = true
            }
        }

        if let unassigned = s.unassignedArtist {
            unassignedSection.isHidden = false
            let scale = Double(max(s.maxArtistMilliseconds, unassigned.milliseconds, 1))
            let isSelected = s.selectedArtistIndex == unassigned.index
            let detail: String
            if s.range == .allTime, let breakdown = sectionLoader.unassignedBreakdownSummary(sourcePath: store.sourcePath) {
                detail = breakdown
            } else {
                detail = UnassignedArtistStat.explanation
            }
            let unassignedNote = "\(FormatSupport.formatDuration(milliseconds: unassigned.milliseconds)) (\(FormatSupport.formatPercent(unassigned.share))) · \(detail)"
            if unassignedNoteLabel.stringValue != unassignedNote { unassignedNoteLabel.stringValue = unassignedNote }
            unassignedRow.configure(
                stat: unassigned,
                ratio: Double(unassigned.milliseconds) / scale,
                isSelected: isSelected,
                hasAnySelection: s.selectedArtistIndex != nil
            ) { [weak self] clickedIndex in
                self?.toggleArtist(index: clickedIndex)
            }
        } else {
            unassignedSection.isHidden = true
        }

        // Genre Breakdown
        let genreSubtitle: String
        if let selected = s.selectedArtist {
            genreSubtitle = s.otherGenreMemberCount > 0
                ? "Filtered to \(selected) · \(s.otherGenreMemberCount) in Other"
                : "Filtered to \(selected)"
        } else if s.totalGenreCount > s.genreBreakdown.count {
            let namedCount = s.genreBreakdown.filter { !$0.isOther }.count
            genreSubtitle = "Top \(namedCount) of \(s.totalGenreCount) · \(s.otherGenreMemberCount) in Other"
        } else {
            genreSubtitle = "Share of recorded time"
        }
        if genreSubtitleLabel.stringValue != genreSubtitle { genreSubtitleLabel.stringValue = genreSubtitle }
        donutChartView.update(genres: s.genreBreakdown, totalMilliseconds: s.totalMilliseconds)

        while genreRowViews.count < s.genreBreakdown.count {
            let row = GenreRowView()
            row.onHoverChanged = { [weak self] key in
                self?.donutChartView.setHoveredGenre(key, notify: false)
            }
            genreRowsStack.addArrangedSubview(row)
            genreRowViews.append(row)
        }
        let hoveredKey = donutChartView.hoveredGenreKey
        for (i, row) in genreRowViews.enumerated() {
            if i < s.genreBreakdown.count {
                let genre = s.genreBreakdown[i]
                row.isHidden = false
                row.configure(genre: genre)
                row.setHighlighted(hoveredKey != nil && row.genreKey == hoveredKey)
            } else {
                row.isHidden = true
            }
        }

        if let artist = s.selectedArtist, let primary = s.genreBreakdown.first, !primary.isOther {
            let subject = s.selectedArtistIsUnknown ? "Unassigned time" : artist
            let genreNote = "\(subject) accounts for \(FormatSupport.formatPercent(primary.shareOfWindowGenre)) of \(primary.name) time (\(FormatSupport.formatMinutes(milliseconds: primary.milliseconds)) of \(FormatSupport.formatMinutes(milliseconds: primary.windowMilliseconds))) in this window."
            if genreNoteLabel.stringValue != genreNote { genreNoteLabel.stringValue = genreNote }
            if genreNoteBox.isHidden { genreNoteBox.isHidden = false }
        } else if !genreNoteBox.isHidden {
            genreNoteBox.isHidden = true
        }

        captureOverviewContextIfNeeded()
    }

    func updateDayDetail(for s: DashboardSnapshot) {
        guard s.chartGranularity == .day,
              let isoDay = selectedDayISO,
              let bucketIdx = s.chartBuckets.firstIndex(where: { $0.key == isoDay }) else {
            dayDetailLoadGeneration &+= 1
            dayArchiveLoadTask?.cancel()
            dayArchiveLoadTask = nil
            isDayArchiveLoading = false
            dayDetailView.isHidden = true
            return
        }
        let wasHidden = dayDetailView.isHidden

        // Explicit synchronous seam for headless captures and legacy tests.
        if usesSynchronousDayArchive {
            dayDetailLoadGeneration &+= 1
            dayArchiveLoadTask?.cancel()
            dayArchiveLoadTask = nil
            isDayArchiveLoading = false
            guard let summary = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: dayDetailArchive,
                isArchiveLoading: false,
                selectedArtistIndex: s.selectedArtistIndex
            ) else {
                dayDetailView.isHidden = true
                return
            }
            dayDetailView.configure(
                summary: summary,
                canStepPrevious: bucketIdx > 0,
                canStepNext: bucketIdx < s.chartBuckets.count - 1
            )
            presentDayDetail(wasHidden: wasHidden)
            return
        }

        // Legacy fallback must remain immediate when sibling days.json is absent:
        // no loading flash, just dashboard aggregates with the honest note.
        let hasDaysFile: Bool = {
            guard let url = DayDetailArchive.siblingURL(beside: store.sourcePath) else { return false }
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }()
        if !hasDaysFile {
            dayDetailLoadGeneration &+= 1
            dayArchiveLoadTask?.cancel()
            dayArchiveLoadTask = nil
            isDayArchiveLoading = false
            guard let summary = DayDetailBuilder.build(
                isoDay: isoDay,
                store: store,
                archive: nil,
                isArchiveLoading: false,
                selectedArtistIndex: s.selectedArtistIndex
            ) else {
                dayDetailView.isHidden = true
                return
            }
            dayDetailView.configure(
                summary: summary,
                canStepPrevious: bucketIdx > 0,
                canStepNext: bucketIdx < s.chartBuckets.count - 1
            )
            presentDayDetail(wasHidden: wasHidden)
            return
        }

        // Production path: lazy off-main load through DayDetailView + DayDetailLoadCache.
        // Loading state renders immediately; stale completions are rejected by the
        // view's generation counter and duplicate concurrent reads coalesce in cache.
        dayDetailLoadGeneration &+= 1
        let generation = dayDetailLoadGeneration
        dayArchiveLoadTask?.cancel()
        dayArchiveLoadTask = nil
        let task = dayDetailView.load(
            isoDay: isoDay,
            store: store,
            dashboardPath: store.sourcePath,
            selectedArtistIndex: s.selectedArtistIndex,
            canStepPrevious: bucketIdx > 0,
            canStepNext: bucketIdx < s.chartBuckets.count - 1
        )
        if let task {
            isDayArchiveLoading = true
            dayArchiveLoadTask = Task { [weak self] in
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.dayDetailLoadGeneration == generation else { return }
                    self.isDayArchiveLoading = false
                }
            }
        } else {
            isDayArchiveLoading = false
        }
        guard dayDetailView.summary != nil else {
            dayDetailView.isHidden = true
            return
        }
        presentDayDetail(wasHidden: wasHidden)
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
            switch period.kind {
            case .year: return .year(period.startYear)
            case .month: return .month(period.startYear, period.startMonth)
            case .era: return nil
            }
        }
        guard s.range == .allTime else { return nil }
        return .all
    }

    func applyHomeOrCalendarChrome() {
        let isHome = currentSection == .overview
        let isDashboard = currentSection == .overview || currentSection == .years
        utilityBar.isHidden = !isDashboard || isHome
        utilityBarHeightConstraint?.constant = isHome ? 0 : 48
        for view in homeOnlyViews { view.isHidden = !isHome }
        for view in calendarOnlyViews { view.isHidden = isHome }
        breakdownSplitView?.genresOnly = isHome
        genreContentView?.prefersWideLayout = isHome
        if !isHome {
            homeRankings.isHidden = true
            breakdownSection.isHidden = false
            topographySection.isHidden = !hasTopographyData
        } else {
            homeRankings.isHidden = false
            breakdownSection.isHidden = !homeRankings.showsBreakdown
            topographySection.isHidden = true
        }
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
        let availableWidth = detailContainer.bounds.width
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

    private static func formatGroupedDuration(milliseconds: Int64) -> String {
        let mins = FormatSupport.roundedMinutes(milliseconds: milliseconds)
        if milliseconds > 0 && mins == 0 { return "<1m" }
        let hours = mins / 60
        let rem = mins % 60
        if hours == 0 { return "\(rem)m" }
        let groupedHours = FormatSupport.groupedInteger(hours)
        if rem == 0 { return "\(groupedHours)h" }
        return "\(groupedHours)h \(rem)m"
    }

    func updateHomeMetrics(for s: DashboardSnapshot, scope: HomeSongScope?) {
        let listeningValue = Self.formatGroupedDuration(milliseconds: s.totalMilliseconds)
        let dailyAvg = Self.formatGroupedDuration(milliseconds: Int64(s.dailyAverageMilliseconds.rounded()))
        let listeningFootnote = "\(dailyAvg) / day · \(FormatSupport.groupedInteger(s.activeDaysCount)) active \(s.activeDaysCount == 1 ? "day" : "days")"
        var listeningHelp = "\(FormatSupport.formatMinutes(milliseconds: s.totalMilliseconds)) across \(FormatSupport.groupedInteger(s.dayCount)) days. Play Activity through \(store.endDate.isoString)."

        func makeDelta(current: Double, prior: Double, suffix: String = "") -> HomeMetricDelta? {
            guard prior > 0 else { return nil }
            let pct = ((current - prior) / prior) * 100.0
            let rounded = Int(pct.rounded())
            let direction: HomeMetricDelta.Direction = rounded > 0 ? .up : (rounded < 0 ? .down : .flat)
            let percentText = rounded > 0 ? "+\(rounded)%" : (rounded < 0 ? "−\(abs(rounded))%" : "0%")
            let text = suffix.isEmpty ? percentText : "\(percentText) \(suffix)"
            return HomeMetricDelta(text: text, direction: direction)
        }

        // Resolve the immediately preceding comparable period (month, year, or rolling N days).
        var listeningDelta: HomeMetricDelta?
        var artistsDelta: HomeMetricDelta?
        var playsDelta: HomeMetricDelta?
        var songsDelta: HomeMetricDelta?
        var priorKey: String?
        var priorDisplayLabel: String?

        if s.selectedArtistIndex == nil && !s.selectedArtistIsUnknown {
            if let period = effectiveHomePeriod(for: s) {
                let prevPeriod: ListeningPeriod?
                switch period.kind {
                case .month:
                    let py = period.startMonth == 1 ? period.startYear - 1 : period.startYear
                    let pm = period.startMonth == 1 ? 12 : period.startMonth - 1
                    prevPeriod = ListeningPeriod.month(year: py, month: pm, in: store)
                    priorKey = String(format: "%04d-%02d", py, pm)
                    priorDisplayLabel = "\(CivilDate.monthNames[pm - 1]) \(py)"
                    let shortLabel = CivilDate.monthNames[pm - 1]
                    if let prev = prevPeriod {
                        let prevEntries = store.entries(inDays: prev.days)
                        let prevMs = prevEntries.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
                        listeningDelta = makeDelta(current: Double(s.totalMilliseconds), prior: Double(prevMs), suffix: "vs \(shortLabel)")
                        if listeningDelta != nil {
                            listeningHelp += " Prior period: \(priorDisplayLabel!) (\(Self.formatGroupedDuration(milliseconds: prevMs)))."
                        }
                        var prevArtistSet = Set<Int>()
                        for entry in prevEntries where !store.artistIsUnknown[entry.artistIndex] && entry.milliseconds > 0 {
                            prevArtistSet.insert(entry.artistIndex)
                        }
                        artistsDelta = makeDelta(current: Double(s.uniqueArtistsCount), prior: Double(prevArtistSet.count))
                    }

                case .year:
                    let py = period.startYear - 1
                    prevPeriod = ListeningPeriod.year(py, in: store)
                    priorKey = String(py)
                    priorDisplayLabel = String(py)
                    if let prev = prevPeriod {
                        let prevEntries = store.entries(inDays: prev.days)
                        let prevMs = prevEntries.reduce(Int64(0)) { SafeMath.saturatingAdd($0, $1.milliseconds) }
                        listeningDelta = makeDelta(current: Double(s.totalMilliseconds), prior: Double(prevMs), suffix: "vs \(py)")
                        if listeningDelta != nil {
                            listeningHelp += " Prior period: \(py) (\(Self.formatGroupedDuration(milliseconds: prevMs)))."
                        }
                        var prevArtistSet = Set<Int>()
                        for entry in prevEntries where !store.artistIsUnknown[entry.artistIndex] && entry.milliseconds > 0 {
                            prevArtistSet.insert(entry.artistIndex)
                        }
                        artistsDelta = makeDelta(current: Double(s.uniqueArtistsCount), prior: Double(prevArtistSet.count))
                    }

                case .era:
                    prevPeriod = nil
                }
            } else if store.period == nil && s.range != .allTime {
                let length = store.windowDayCount(for: s.range)
                priorDisplayLabel = "prior \(length)d"
                if let eqScope = EqualWindow.Scope(range: s.range, customDayCount: s.customDayCount) {
                    let earliestNeeded = store.endDayNumber - (2 * length) + 1
                    var dayTotals: [Int: Int64] = [:]
                    var priorArtistSet = Set<Int>()
                    let priorEnd = store.endDayNumber - length
                    for entry in store.entries where entry.daysAgo >= 0 {
                        let dayNum = store.endDayNumber - entry.daysAgo
                        guard dayNum >= earliestNeeded, dayNum <= store.endDayNumber, entry.milliseconds > 0 else { continue }
                        dayTotals[dayNum] = SafeMath.saturatingAdd(dayTotals[dayNum] ?? 0, entry.milliseconds)
                        if dayNum <= priorEnd && !store.artistIsUnknown[entry.artistIndex] {
                            priorArtistSet.insert(entry.artistIndex)
                        }
                    }
                    let observations = dayTotals.compactMap { dayNum, ms in
                        EqualWindow.Observation(dayNumber: dayNum, milliseconds: ms, isPartial: false)
                    }
                    if let window = EqualWindow(scope: eqScope, endingOn: store.endDayNumber, observations: observations),
                       let comp = window.comparison,
                       !comp.hasZeroDenominator,
                       !comp.currentIsPartial {
                        listeningDelta = makeDelta(
                            current: Double(comp.currentMilliseconds),
                            prior: Double(comp.priorMilliseconds),
                            suffix: "vs prior \(length)d"
                        )
                        artistsDelta = makeDelta(
                            current: Double(s.uniqueArtistsCount),
                            prior: Double(priorArtistSet.count)
                        )
                    }
                }
            }
        }

        // Total plays & unique songs: accurate scoped counts only (never substitute events or all-time).
        let playsValue: String
        let playsFootnote: String
        let playsAvailable: Bool
        var playsHelp: String
        let songsValue: String
        let songsFootnote: String
        let songsAvailable: Bool
        var songsHelp: String

        func formatRate(_ value: Double, unit: String) -> String {
            if value >= 100 { return "\(FormatSupport.groupedInteger(Int(value.rounded()))) \(unit)" }
            if value >= 10 { return String(format: "%.0f %@", value, unit) }
            return String(format: "%.1f %@", value, unit)
        }

        if let scope {
            let statsKey: String
            switch scope {
            case .all: statsKey = "all"
            case .year(let y): statsKey = String(y)
            case .month(let y, let m): statsKey = String(format: "%04d-%02d", y, m)
            }
            var resolvedPlaysCount: Int?
            var resolvedPlaysThrough: String?
            var resolvedPlaysDays: Int?
            if let statsPeriod = homeStatsArchive?.periods.first(where: { $0.key == statsKey }) {
                resolvedPlaysCount = statsPeriod.plays
                resolvedPlaysThrough = homeStatsArchive?.through
                if let first = CivilDate.parseISO(statsPeriod.firstDay),
                   let last = CivilDate.parseISO(statsPeriod.lastDay),
                   last.dayNumber >= first.dayNumber {
                    resolvedPlaysDays = last.dayNumber - first.dayNumber + 1
                }
                playsValue = FormatSupport.groupedInteger(statsPeriod.plays)
                playsAvailable = true
                let throughNote = (resolvedPlaysThrough.map { $0 < s.endDateISO ? " (through \(CivilDate.parseISO($0)?.monthDayYear ?? $0))" : "" }) ?? ""
                playsHelp = "Total plays from Daily Tracks for \(statsKey == "all" ? "All Time" : statsKey)\(throughNote). Click to open Statistics."
            } else if let archive = homeSongsArchive {
                let prefix = scope.prefix
                let totalPlays = archive.songs.reduce(0) { sum, song in
                    let count = prefix.isEmpty ? song.totalPlays : song.months.reduce(0) {
                        $0 + ($1.month.hasPrefix(prefix) ? $1.plays : 0)
                    }
                    return sum + count
                }
                resolvedPlaysCount = totalPlays
                resolvedPlaysThrough = archive.through
                playsValue = FormatSupport.groupedInteger(totalPlays)
                playsAvailable = true
                let throughNote = archive.through < s.endDateISO
                    ? " (through \(CivilDate.parseISO(archive.through)?.monthDayYear ?? archive.through))"
                    : ""
                playsHelp = "Sum of song plays from Daily Tracks\(throughNote). Click to open Songs."
            } else {
                playsValue = "—"
                playsAvailable = false
                playsHelp = "Accurate play counts are unavailable for this snapshot."
            }

            if let count = resolvedPlaysCount {
                if let days = resolvedPlaysDays, days > 0 {
                    playsFootnote = formatRate(Double(count) / Double(days), unit: "/ day")
                } else if let through = resolvedPlaysThrough,
                          let throughCivil = CivilDate.parseISO(through),
                          throughCivil.dayNumber >= s.windowStartDayNumber {
                    let coveredDays = min(throughCivil.dayNumber, s.endDayNumber) - s.windowStartDayNumber + 1
                    playsFootnote = coveredDays > 0
                        ? formatRate(Double(count) / Double(coveredDays), unit: "/ day")
                        : "Open breakdown"
                } else {
                    playsFootnote = "Open breakdown"
                }

                if let priorKey {
                    let priorPlays: Int?
                    if let prevStats = homeStatsArchive?.periods.first(where: { $0.key == priorKey }) {
                        priorPlays = prevStats.plays
                    } else if let archive = homeSongsArchive {
                        let sum = archive.songs.reduce(0) { total, song in
                            total + song.months.reduce(0) { $0 + ($1.month.hasPrefix(priorKey) ? $1.plays : 0) }
                        }
                        priorPlays = sum > 0 ? sum : nil
                    } else {
                        priorPlays = nil
                    }
                    if let priorPlays {
                        playsDelta = makeDelta(current: Double(count), prior: Double(priorPlays))
                        if let priorDisplayLabel, playsDelta != nil {
                            playsHelp += " Compared to \(priorDisplayLabel) (\(FormatSupport.groupedInteger(priorPlays)))."
                        }
                    }
                }
            } else {
                playsFootnote = "Not in snapshot"
            }

            if let archive = homeSongsArchive {
                let prefix = scope.prefix
                let uniqueCount = archive.songs.reduce(0) { sum, song in
                    let played = prefix.isEmpty ? song.totalPlays > 0 : song.months.contains {
                        $0.month.hasPrefix(prefix) && $0.plays > 0
                    }
                    return sum + (played ? 1 : 0)
                }
                songsValue = FormatSupport.groupedInteger(uniqueCount)
                songsAvailable = true
                let throughNote = archive.through < s.endDateISO
                    ? " (through \(CivilDate.parseISO(archive.through)?.monthDayYear ?? archive.through))"
                    : ""
                songsHelp = "Unique songs played in this period from Daily Tracks\(throughNote). Click to browse Songs."
                if uniqueCount > 0, let plays = resolvedPlaysCount {
                    songsFootnote = formatRate(Double(plays) / Double(uniqueCount), unit: "plays / song")
                } else {
                    songsFootnote = "Open songs"
                }

                if let priorKey {
                    let priorUnique = archive.songs.reduce(0) { sum, song in
                        let played = song.months.contains { $0.month.hasPrefix(priorKey) && $0.plays > 0 }
                        return sum + (played ? 1 : 0)
                    }
                    if priorUnique > 0 {
                        songsDelta = makeDelta(current: Double(uniqueCount), prior: Double(priorUnique))
                        if let priorDisplayLabel, songsDelta != nil {
                            songsHelp += " Compared to \(priorDisplayLabel) (\(FormatSupport.groupedInteger(priorUnique)))."
                        }
                    }
                }
            } else {
                songsValue = "—"
                songsAvailable = false
                songsFootnote = "Not in snapshot"
                songsHelp = "Unique song counts are unavailable for this snapshot."
            }
        } else {
            let reason = s.selectedArtist != nil ? "Unfiltered only" : "All, year, or month"
            playsValue = "—"
            playsAvailable = false
            playsFootnote = reason
            playsHelp = "Scoped play counts are only available for unfiltered All Time, calendar years, and calendar months."
            songsValue = "—"
            songsAvailable = false
            songsFootnote = reason
            songsHelp = "Scoped unique song counts are only available for unfiltered All Time, calendar years, and calendar months."
        }

        let artistsFootnote: String = {
            if s.selectedArtistIsUnknown { return "Unassigned bucket" }
            if let genre = s.selectedArtistGenre, let rank = s.selectedArtistRank {
                return "\(genre) · #\(rank)"
            }
            return "\(FormatSupport.groupedInteger(s.windowGenreCount)) \(s.windowGenreCount == 1 ? "genre" : "genres")"
        }()
        var artistsHelp = "Unique credited artists in this period. Click to browse Artists."
        if let priorDisplayLabel, artistsDelta != nil {
            artistsHelp += " Compared to \(priorDisplayLabel)."
        }

        homeMetricsRow.update(data: HomeMetricsData(
            listeningTime: listeningValue,
            listeningFootnote: listeningFootnote,
            listeningDelta: listeningDelta,
            listeningHelp: listeningHelp,
            totalPlays: playsValue,
            playsFootnote: playsFootnote,
            playsDelta: playsDelta,
            playsAvailable: playsAvailable,
            playsHelp: playsHelp,
            uniqueArtists: FormatSupport.groupedInteger(s.uniqueArtistsCount),
            artistsFootnote: artistsFootnote,
            artistsDelta: artistsDelta,
            artistsHelp: artistsHelp,
            uniqueSongs: songsValue,
            songsFootnote: songsFootnote,
            songsDelta: songsDelta,
            songsAvailable: songsAvailable,
            songsHelp: songsHelp,
            activeArtistFilter: s.selectedArtist
        ))
    }

    func presentDayDetail(wasHidden: Bool) {
        dayDetailView.isHidden = false
        if wasHidden && window?.isVisible == true && !AppSettings.shared.shouldReduceMotion() {
            Motion.pulse(
                dayDetailView,
                from: 0.72,
                duration: Motion.standard,
                curve: .emphasis,
                reduceMotion: AppSettings.shared.shouldReduceMotion()
            )
        } else {
            Motion.settle(dayDetailView)
        }
    }
}
