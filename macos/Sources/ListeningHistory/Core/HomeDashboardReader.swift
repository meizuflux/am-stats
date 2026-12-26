import DuckDB
import Foundation

/// Only the small display result is cached with a Home request.
struct HomeGenreBreakdown: Equatable, Sendable {
    let items: [GenreStat]
    let totalMilliseconds: Int64
    let otherMemberCount: Int
}

enum HomeDashboardReader {
    static func decode(
        _ result: ResultSet, range: ListeningQuery, coverage: ListeningDatabaseCoverage
    ) throws -> [DashboardRow] {
        let dates = result[0].cast(to: String.self)
        let artists = result[1].cast(to: String.self)
        let genres = result[2].cast(to: String.self)
        let durations = result[3].cast(to: Int64.self)
        let minimums = result[4].cast(to: Int64.self)
        var rows: [DashboardRow] = []
        var total: Int64 = 0
        for (offset, duration) in durations.enumerated() {
            let i = DBInt(offset)
            guard let date = dates[i], let day = CivilDate.parseISO(date),
                  CivilDate.isSupported(day), day.isoString == date,
                  (range.startDate...range.endDate).contains(date),
                  let first = coverage.activityStartDate, let last = coverage.activityEndDate,
                  first <= date, date <= last,
                  let duration, duration > 0, let minimum = minimums[i], minimum > 0,
                  let sum = SafeMath.adding(total, duration) else {
                throw ListeningDatabaseError.invalidDatabase
            }
            let artist = artists[i], genre = genres[i]
            for value in [artist, genre].compactMap({ $0 }) {
                guard value.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil else {
                    throw ListeningDatabaseError.invalidDatabase
                }
            }
            total = sum
            rows.append(DashboardRow(date: date, artist: artist, genre: genre, milliseconds: duration))
        }
        return rows
    }

    static func genres(
        session: ListeningDatabase.Session, request: HomeDatabaseRequest, current: ListeningSummary
    ) throws -> HomeGenreBreakdown? {
        guard current.activityCoverage != .none, let expected = current.durationMilliseconds,
              let end = CivilDate.parseISO(request.endDate),
              var rows = try session.dashboardRows(startDate: request.startDate, endDate: request.endDate)
        else { return nil }

        // The legacy store indexes exact display strings. Fold only aliases of
        // the selected artist, retaining all other rows for window shares.
        let selected = request.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let selected, !selected.isEmpty {
            let key = ListeningDatabase.canonicalArtistKey(selected)
            for i in rows.indices where ListeningDatabase.canonicalArtistKey(rows[i].artist) == key {
                let row = rows[i]
                rows[i] = DashboardRow(date: row.date, artist: selected, genre: row.genre,
                                       milliseconds: row.milliseconds)
            }
        }

        // Reuse the existing unknown/Other grouping on a private, scoped store.
        // No mutation of the window's store or its selection is involved.
        let scoped = DashboardStore(rawRows: rows, endDate: end)
        scoped.setRange(.allTime)
        if let selected, !selected.isEmpty, !scoped.toggleArtist(named: selected) {
            guard expected == 0 else { throw ListeningDatabaseError.invalidDatabase }
            return HomeGenreBreakdown(items: [], totalMilliseconds: 0, otherMemberCount: 0)
        }
        let snapshot = scoped.snapshot
        guard snapshot.totalMilliseconds == expected else { throw ListeningDatabaseError.invalidDatabase }
        return HomeGenreBreakdown(items: snapshot.genreBreakdown, totalMilliseconds: expected,
                                  otherMemberCount: snapshot.otherGenreMemberCount)
    }
}
