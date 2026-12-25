import Foundation

/// Controller-owned navigation state for drilled periods and the Overview
/// context restored on return. `DashboardStore` remains authoritative for the
/// active period, range, and artist selection.
struct PeriodNavigationState: Equatable {
    struct OverviewContext: Equatable {
        var range: TimeRange = .days30
        var customDays: Int?
        var artistIndex: Int?
    }

    enum BackDestination: Equatable {
        case parent(ListeningPeriod)
        case overview
    }

    private(set) var drilledParentPeriod: ListeningPeriod?
    private(set) var drilledFromOverview = false
    private(set) var overviewContext: OverviewContext

    init(overviewContext: OverviewContext = OverviewContext()) {
        self.overviewContext = overviewContext
    }

    mutating func captureOverview(range: TimeRange, customDays: Int?, artistIndex: Int?) {
        overviewContext = OverviewContext(
            range: range, customDays: range == .custom ? customDays : nil, artistIndex: artistIndex
        )
    }

    mutating func refreshOverviewRange(_ range: TimeRange, customDays: Int?) {
        overviewContext.range = range
        overviewContext.customDays = range == .custom ? customDays : nil
    }

    /// Clears drill state while keeping Overview's restoration context.
    @discardableResult
    mutating func clearDrill() -> Bool {
        let hadDrill = drilledParentPeriod != nil || drilledFromOverview
        drilledParentPeriod = nil
        drilledFromOverview = false
        return hadDrill
    }

    @discardableResult
    mutating func reset() -> Bool {
        let hadDrill = clearDrill()
        overviewContext = OverviewContext()
        return hadDrill
    }

    mutating func beginYearDrill(fromOverview: Bool) {
        if fromOverview { drilledFromOverview = true }
        drilledParentPeriod = nil
    }

    /// Preserves an existing year parent or resolves the target year lazily.
    mutating func recordMonthDrill(
        existingYearPeriod: ListeningPeriod?,
        targetYear: Int,
        resolveYear: () -> ListeningPeriod?
    ) {
        if let existingYearPeriod {
            drilledParentPeriod = existingYearPeriod
        } else if drilledParentPeriod?.startYear != targetYear {
            drilledParentPeriod = resolveYear()
        }
    }

    /// Consumes the next back destination, if any.
    @discardableResult
    mutating func stepBack() -> BackDestination? {
        if let parent = drilledParentPeriod {
            drilledParentPeriod = nil
            return .parent(parent)
        }
        if drilledFromOverview {
            drilledFromOverview = false
            return .overview
        }
        return nil
    }
}
