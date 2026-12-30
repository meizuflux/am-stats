struct ListeningRhythm: Equatable {
    let weekdays: [Int64]
    let hours: [Int64]

    init(snapshot: DashboardSnapshot, period: ListeningPeriod?) {
        var days = [Int64](repeating: 0, count: 7)
        for (offset, day) in snapshot.dailySeries.enumerated() {
            // Monday is four days after the Unix epoch's Thursday.
            let index = ((snapshot.windowStartDayNumber + offset + 3) % 7 + 7) % 7
            days[index] = SafeMath.saturatingAdd(days[index], day.milliseconds)
        }
        weekdays = days
        hours = []
    }
}
