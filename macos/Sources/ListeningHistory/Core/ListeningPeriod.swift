import Foundation

struct ListeningPeriod: Equatable {
    enum Kind { case year, month, era }
    let kind: Kind
    let title: String
    let days: ClosedRange<Int>
    let note: String

    var span: String {
        TimeRange.rangeLabel(start: CivilDate.fromDayNumber(days.lowerBound),
                             end: CivilDate.fromDayNumber(days.upperBound))
    }

    var startYear: Int { CivilDate.fromDayNumber(days.lowerBound).year }
    var startMonth: Int { CivilDate.fromDayNumber(days.lowerBound).month }

    static func latestListeningYear(in store: DashboardStore) -> Self? {
        guard let latest = store.entries.last(where: { $0.daysAgo >= 0 && $0.milliseconds > 0 }) else { return nil }
        return year(CivilDate.fromDayNumber(store.endDayNumber - latest.daysAgo).year, in: store)
    }

    static func year(_ year: Int, in store: DashboardStore) -> Self? {
        let start = max(store.allTimeStartDayNumber, CivilDate(year: year, month: 1, day: 1).dayNumber)
        let end = min(store.endDayNumber, CivilDate(year: year, month: 12, day: 31).dayNumber)
        guard start <= end else { return nil }
        let days = Set(store.entries.lazy.filter { $0.daysAgo >= 0 }.map { store.endDayNumber - $0.daysAgo })
        let count = days.filter { (start...end).contains($0) }.count
        return Self(kind: .year, title: String(year), days: start...end, note: "\(count) days with records")
    }

    static func month(year: Int, month: Int, in store: DashboardStore) -> Self? {
        guard (1...12).contains(month) else { return nil }
        let monthStart = CivilDate(year: year, month: month, day: 1).dayNumber
        let nextYear = month == 12 ? year + 1 : year
        let nextMonth = month == 12 ? 1 : month + 1
        let monthEnd = CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber - 1
        let start = max(store.allTimeStartDayNumber, monthStart)
        let end = min(store.endDayNumber, monthEnd)
        guard start <= end else { return nil }
        let label = "\(CivilDate.monthNames[month - 1]) \(year)"
        return Self(kind: .month, title: label, days: start...end, note: "Daily breakdown")
    }

    static func years(in store: DashboardStore) -> [Self] {
        let days = Set(store.entries.filter { $0.daysAgo >= 0 }.map { store.endDayNumber - $0.daysAgo })
        let years = Set(days.map { CivilDate.fromDayNumber($0).year })
        return years.sorted().map { year in
            let start = max(store.allTimeStartDayNumber, CivilDate(year: year, month: 1, day: 1).dayNumber)
            let end = min(store.endDayNumber, CivilDate(year: year, month: 12, day: 31).dayNumber)
            let count = days.filter { (start...end).contains($0) }.count
            return Self(kind: .year, title: String(year), days: start...end,
                        note: "\(count) days with records")
        }
    }


}
