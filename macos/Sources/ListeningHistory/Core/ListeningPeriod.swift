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

    private struct Report: Decodable {
        struct Validation: Decodable { let actual_recorded_ms: Int64 }
        struct Primary: Decodable { let eras_compact: [Era] }
        struct Era: Decodable {
            let block_start_monday, start_monday, end_sunday, confidence: String
            let supported_weeks: Int
        }
        let validation: Validation
        let primary: Primary
    }

    static func eras(in store: DashboardStore) -> [Self] {
        guard let path = store.sourcePath else { return [] }
        let file = URL(fileURLWithPath: path)
        guard file.lastPathComponent == "dashboard.json",
              let data = try? Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent("eras.json")),
              let report = try? JSONDecoder().decode(Report.self, from: data),
              report.validation.actual_recorded_ms >= 0,
              report.validation.actual_recorded_ms == store.computeTotalMilliseconds(for: .allTime)
        else { return [] }
        var periods: [Self] = []
        for era in report.primary.eras_compact {
            guard era.supported_weeks >= 0,
                  let first = CivilDate.parseISO(era.start_monday),
                  let last = CivilDate.parseISO(era.end_sunday),
                  CivilDate.isSupported(first), CivilDate.isSupported(last) else { return [] }
            let start = max(first.dayNumber, store.allTimeStartDayNumber)
            let end = min(last.dayNumber, store.endDayNumber)
            guard start <= end, start > (periods.last?.days.upperBound ?? Int.min) else { return [] }
            let label = era.start_monday != era.block_start_monday ? "Possible shift" :
                (periods.isEmpty ? "First period" : "After a gap")
            periods.append(Self(kind: .era, title: "Era \(periods.count + 1)", days: start...end,
                                note: "\(label) · \(era.supported_weeks) weeks of data · \(era.confidence) confidence"))
        }
        return periods
    }
}
