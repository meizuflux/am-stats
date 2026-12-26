struct ListeningRhythm: Equatable {
    let weekdays: [Int64]
    let hours: [Int64]

    init(snapshot: DashboardSnapshot, period: ListeningPeriod?, archive: TopographyArchive?) {
        var days = [Int64](repeating: 0, count: 7)
        for (offset, day) in snapshot.dailySeries.enumerated() {
            // Monday is four days after the Unix epoch's Thursday.
            let index = ((snapshot.windowStartDayNumber + offset + 3) % 7 + 7) % 7
            days[index] = SafeMath.saturatingAdd(days[index], day.milliseconds)
        }
        weekdays = days
        guard snapshot.selectedArtistIndex == nil, snapshot.range == .allTime,
              let archive, archive.hasUsableShape else { hours = []; return }
        guard let period else { hours = archive.byHour; return }
        guard let year = archive.byYear[String(period.startYear)] else { hours = []; return }
        switch period.kind {
        case .year:
            hours = year.monthHour.reduce([Int64](repeating: 0, count: 24)) { total, row in
                zip(total, row).map { SafeMath.saturatingAdd($0, $1) }
            }
        case .month: hours = year.monthHour[period.startMonth - 1]
        case .era: hours = []
        }
    }
}
