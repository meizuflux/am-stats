import Foundation

// MARK: - Presentation and sorting

enum StatisticsSort: Int, CaseIterable, Sendable {
    case plays = 0
    case time = 1
    case skips = 2

    var title: String {
        switch self {
        case .plays: return "Plays"
        case .time: return "Time"
        case .skips: return "Skips"
        }
    }
}

enum StatisticsPresentation {
    static func periodTitle(for key: String) -> String {
        if key == "all" { return "All time" }
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 1, key.count == 4, Int(key) != nil { return key }
        if parts.count == 2, key.count == 7, Int(parts[0]) != nil, let month = Int(parts[1]),
           (1...12).contains(month) {
            return "\(CivilDate.monthNames[month - 1]) \(parts[0])"
        }
        return key
    }

    static func rangeLabel(for period: StatisticsPeriod) -> String {
        guard let first = CivilDate.parseISO(period.firstDay),
              let last = CivilDate.parseISO(period.lastDay),
              first.dayNumber <= last.dayNumber else {
            return "\(period.firstDay) – \(period.lastDay)"
        }
        return TimeRange.rangeLabel(start: first, end: last)
    }

    /// Sorts only within an already-trimmed displayed list. Play order keeps
    /// the canonical top-100 ranking; other orders are deterministic ties.
    static func sort(_ ranks: [StatisticsRank], by sort: StatisticsSort) -> [StatisticsRank] {
        switch sort {
        case .plays:
            return ranks.sorted(by: StatisticsArchive.rankOrder)
        case .time:
            return ranks.sorted { lhs, rhs in
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.skips > rhs.skips
            }
        case .skips:
            return ranks.sorted { lhs, rhs in
                if lhs.skips != rhs.skips { return lhs.skips > rhs.skips }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                return lhs.name < rhs.name
            }
        }
    }

    static func sourceSummary(sourcePath: String?, through: String, periodCount: Int) -> String {
        let throughText = CivilDate.parseISO(through)?.monthDayYear ?? through
        let periods = "\(periodCount) \(periodCount == 1 ? "period" : "periods")"
        return FormatSupport.sourceSummary(
            files: StatisticsArchive.fileName,
            besideDashboard: FormatSupport.isDashboardPath(sourcePath),
            through: throughText,
            details: [periods]
        )
    }
}
