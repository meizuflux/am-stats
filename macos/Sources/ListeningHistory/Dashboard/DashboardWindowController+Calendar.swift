import AppKit

extension DashboardWindowController {
    /// Clears any selected chart day / Day Inspector drilldown. Called whenever
    /// the active time range changes so stale day selection never survives.
    @discardableResult
    func clearDaySelectionForRangeChange() -> Bool {
        let hadDay = selectedDayISO != nil
        guard hadDay else { return false }
        selectedDayISO = nil
        calendarJournalView.updateSelectedDay(nil, openInspector: false)
        updateResetControlState()
        return true
    }

    @objc func browseCalendar() {
        navigation.select(.years, preferredYear: store.period?.startYear)
    }

    @discardableResult
    func selectDay(_ isoDay: String?) -> Bool {
        guard let isoDay else {
            guard selectedDayISO != nil else { return false }
            selectedDayISO = nil
            calendarJournalView.updateSelectedDay(nil, openInspector: false)
            updateResetControlState()
            return true
        }
        guard let civil = CivilDate.parseISO(isoDay),
              civil.dayNumber >= store.allTimeStartDayNumber,
              civil.dayNumber <= store.endDayNumber else {
            return false
        }
        discardForwardDates()
        selectedDayISO = isoDay
        calendarJournalView.updateSelectedDay(isoDay, openInspector: true)
        loadCalendarInspector(for: isoDay)
        updateResetControlState()
        return true
    }

    @discardableResult
    func clearSelectedDay() -> Bool {
        selectDay(nil)
    }

    @discardableResult
    func stepSelectedDay(_ delta: Int) -> Bool {
        guard let current = selectedDayISO,
              let civil = CivilDate.parseISO(current) else {
            return false
        }
        let nextDayNum = civil.dayNumber + delta
        guard nextDayNum >= store.allTimeStartDayNumber,
              nextDayNum <= store.endDayNumber else {
            return false
        }
        let nextISO = CivilDate.fromDayNumber(nextDayNum).isoString
        guard selectDay(nextISO) else { return false }
        calendarJournalView.scrollToDay(iso: nextISO)
        return true
    }

    func updateCalendarJournal(for s: DashboardSnapshot) {
        let years = ListeningPeriod.years(in: store).map(\.startYear)
        let fullRange = store.allTimeStartDayNumber...store.endDayNumber
        let totals = store.dailyTotals(in: fullRange, artistIndex: store.selectedArtistIndex)
        let activeYear: Int?
        if let period = store.period, period.kind == .year || period.kind == .month {
            activeYear = period.startYear
        } else {
            activeYear = nil
        }
        let coverageByDay: [Int: CalendarDayCoverage]?
        if let url = ListeningDatabaseLocation.url(beside: store.sourcePath) {
            let startISO = CivilDate.fromDayNumber(fullRange.lowerBound).isoString
            let endISO = CivilDate.fromDayNumber(fullRange.upperBound).isoString
            coverageByDay = try? ListeningDatabase.withReadOnlySession(at: url) { session in
                try session.dayCoverageMap(startDate: startISO, endDate: endISO)
            }
        } else {
            coverageByDay = nil
        }
        calendarJournalView.configure(
            years: years,
            activeYear: activeYear,
            dailyTotals: totals,
            validRange: fullRange,
            selectedDayISO: selectedDayISO,
            artistName: s.selectedArtist,
            descendingMonths: true,
            coverageByDay: coverageByDay
        )
        if let selectedDayISO {
            loadCalendarInspector(for: selectedDayISO)
        } else {
            calendarJournalView.inspectorView.clear()
        }
    }

    func loadCalendarInspector(for isoDay: String) {
        guard let civil = CivilDate.parseISO(isoDay) else { return }
        let canPrev = civil.dayNumber > store.allTimeStartDayNumber
        let canNext = civil.dayNumber < store.endDayNumber
        if usesSynchronousDayArchive,
           let summary = DayDetailBuilder.build(
               isoDay: isoDay,
               store: store,
               archive: dayDetailArchive,
               isArchiveLoading: false,
               selectedArtistIndex: store.selectedArtistIndex
           ) {
            calendarJournalView.inspectorView.apply(summary: summary)
            return
        }
        calendarJournalView.inspectorView.load(
            isoDay: isoDay,
            store: store,
            selectedArtistIndex: store.selectedArtistIndex,
            canStepPrevious: canPrev,
            canStepNext: canNext
        )
    }

    func loadDayDetailArchiveSynchronouslyIfPresent() {
        usesSynchronousDayArchive = true
        dayDetailArchive = DayDetailArchive.load(beside: store.sourcePath)
        if let selectedDayISO {
            loadCalendarInspector(for: selectedDayISO)
        }
    }
}
