import AppKit

extension DashboardWindowController {
    func restoreSessionState(afterImport: Bool) {
        session.restore(afterImport: afterImport, apply: applySessionState) {
            if settings.startWithSidebarCollapsed {
                navigation.setSidebarCollapsed(true, animated: false)
            }
        }
    }

    private func applySessionState(_ state: SessionState) {
        if let year = state.homeCalendarYear,
           let saved = ListeningPeriod.years(in: store).first(where: { $0.startYear == year }) {
            homeYear = saved
            showingHomeYear = true
        } else {
            showingHomeYear = state.homeUsesLatestYear == true && homeYear != nil
        }
        if let range = state.resolvedRange {
            periodNavigation.refreshOverviewRange(range, customDays: state.overviewCustomDays)
            if state.overviewPeriod == nil {
                if range == .custom {
                    _ = store.setCustomRange(days: state.overviewCustomDays ?? 30)
                    periodNavigation.refreshOverviewRange(range, customDays: store.customDayCount)
                } else {
                    _ = store.setRange(range)
                }
            }
        }
        if let section = state.resolvedSection, section != .overview, !section.isWorkInProgress {
            let available: Bool
            switch section {
            case .years:
                available = !ListeningPeriod.years(in: store).isEmpty
            default:
                available = true
            }
            if available {
                navigation.select(section)
            }
        }
        if let savedPeriod = state.overviewPeriod, let period = session.resolvePeriod(savedPeriod, in: store) {
            let expectedSection: HistorySection = period.kind == .year ? .years : .eras
            if currentSection == .overview, period == homeYear, state.homeUsesLatestYear != false {
                showingHomeYear = true
                store.selectPeriod(period)
            } else if currentSection == expectedSection {
                store.selectPeriod(period)
            }
        }
        if currentSection == .overview { restoreOverviewContext() }
        if let collapsed = state.sidebarCollapsed {
            navigation.setSidebarCollapsed(collapsed, animated: false)
        } else if settings.startWithSidebarCollapsed {
            navigation.setSidebarCollapsed(true, animated: false)
        }
    }

    /// Snapshots the current dashboard UI state. Returns nil before the
    /// dashboard UI exists (for example an error-only window).
    func currentSessionState() -> SessionState? {
        guard didBuildDashboard else { return nil }
        if currentSection == .overview, store.period == nil {
            periodNavigation.refreshOverviewRange(store.selectedRange, customDays: store.customDayCount)
        }
        let frame = window.map { SessionState.Frame(rect: $0.frame) }
        var period: SessionState.Period?
        if let active = store.period, currentSection == .years || currentSection == .eras || currentSection == .overview {
            let persistable = active.kind == .month ? periodNavigation.drilledParentPeriod : active
            if let persistable {
                period = SessionState.Period(
                    kind: persistable.kind == .year ? "year" : "era",
                    lowerDay: persistable.days.lowerBound,
                    upperDay: persistable.days.upperBound
                )
            }
        }
        var state = SessionState(
            windowFrame: frame,
            section: currentSection.rawValue,
            sidebarCollapsed: navigation.isSidebarCollapsed,
            overviewRange: periodNavigation.overviewContext.range.rawValue,
            overviewCustomDays: periodNavigation.overviewContext.range == .custom
                ? periodNavigation.overviewContext.customDays : nil,
            overviewPeriod: period
        ).sanitized()
        state.homeCalendarYear = showingHomeYear ? homeYear?.startYear : nil
        state.homeUsesLatestYear = showingHomeYear && homeYear == latestYear
        return state
    }

    /// Writes the current UI state immediately. Called on termination,
    /// deactivation, section/range/sidebar changes, and window close.
    func saveSessionState(frameOnly: Bool = false) {
        session.save(
            frameOnly: frameOnly,
            capturing: usesSynchronousStatisticsCapture,
            animating: isImportMorphAnimating,
            snapshot: currentSessionState
        )
    }
}
