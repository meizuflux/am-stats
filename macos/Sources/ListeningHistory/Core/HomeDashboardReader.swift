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

    private struct GenreKey: Hashable {
        /// nil is the explicit Unknown genre bucket; non-nil is a trimmed label.
        let name: String?
    }

    private struct GenreAccumulator {
        let index: Int
        let name: String
        let isUnknown: Bool
        var windowMilliseconds: Int64 = 0
        var filteredMilliseconds: Int64 = 0
    }

    static func genres(
        session: ListeningDatabase.Session, request: HomeDatabaseRequest, current: ListeningSummary
    ) throws -> HomeGenreBreakdown? {
        guard current.activityCoverage != .none, let expected = current.durationMilliseconds,
              CivilDate.parseISO(request.startDate) != nil,
              CivilDate.parseISO(request.endDate) != nil,
              let rows = try session.genreArtistTotals(
                  startDate: request.startDate, endDate: request.endDate)
        else { return nil }

        let selected = request.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedKey: String? = selected.flatMap { value in
            value.isEmpty ? nil : ListeningDatabase.canonicalArtistKey(value)
        }
        var matchedSelected = selectedKey == nil

        var accumulators: [GenreKey: GenreAccumulator] = [:]
        var nextIndex = 0

        func genreName(for raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        for row in rows {
            let key = GenreKey(name: genreName(for: row.genre))
            let matchesSelected: Bool
            if let selectedKey {
                matchesSelected = ListeningDatabase.canonicalArtistKey(row.artistName) == selectedKey
                if matchesSelected { matchedSelected = true }
            } else {
                matchesSelected = true
            }
            let total = row.milliseconds
            if var accumulator = accumulators[key] {
                accumulator.windowMilliseconds = SafeMath.saturatingAdd(
                    accumulator.windowMilliseconds, total)
                if matchesSelected {
                    accumulator.filteredMilliseconds = SafeMath.saturatingAdd(
                        accumulator.filteredMilliseconds, total)
                }
                accumulators[key] = accumulator
            } else {
                let accumulator = GenreAccumulator(
                    index: nextIndex,
                    name: key.name ?? "Unknown genre",
                    isUnknown: key.name == nil,
                    windowMilliseconds: total,
                    filteredMilliseconds: matchesSelected ? total : 0
                )
                nextIndex += 1
                accumulators[key] = accumulator
            }
        }

        guard matchedSelected else {
            guard expected == 0 else { throw ListeningDatabaseError.invalidDatabase }
            return HomeGenreBreakdown(items: [], totalMilliseconds: 0, otherMemberCount: 0)
        }

        var filteredTotal: Int64 = 0
        for accumulator in accumulators.values {
            filteredTotal = SafeMath.saturatingAdd(filteredTotal, accumulator.filteredMilliseconds)
        }
        guard filteredTotal == expected else { throw ListeningDatabaseError.invalidDatabase }
        return makeBreakdown(accumulators: Array(accumulators.values), totalMilliseconds: expected)
    }

    /// Shared pure grouping logic matching `DashboardStore`'s genre breakdown:
    /// filtered totals drive shares, while window totals preserve all rows.
    private static func makeBreakdown(
        accumulators: [GenreAccumulator], totalMilliseconds expected: Int64
    ) -> HomeGenreBreakdown {
        let filteredDenom = Double(max(expected, 1))
        let ordered = accumulators
            .filter { $0.filteredMilliseconds > 0 }
            .sorted { lhs, rhs in
                if lhs.filteredMilliseconds != rhs.filteredMilliseconds {
                    return lhs.filteredMilliseconds > rhs.filteredMilliseconds
                }
                return lhs.name < rhs.name
            }
        let fullGenres: [GenreStat] = ordered.map { accumulator in
            let ms = accumulator.filteredMilliseconds
            let winMs = accumulator.windowMilliseconds
            let unknown = accumulator.isUnknown
            return GenreStat(
                index: accumulator.index,
                key: unknown ? "genre:unknown" : "genre:\(accumulator.index)",
                name: unknown ? "Unknown genre" : accumulator.name,
                milliseconds: ms,
                minutes: FormatSupport.roundedMinutes(milliseconds: ms),
                share: Double(ms) / filteredDenom,
                windowMilliseconds: winMs,
                windowMinutes: FormatSupport.roundedMinutes(milliseconds: winMs),
                shareOfWindowGenre: winMs > 0 ? Double(ms) / Double(winMs) : 0,
                isOther: false,
                isUnknown: unknown,
                memberCount: 1
            )
        }

        let visibleGenres: [GenreStat]
        var otherMemberCount = 0
        if fullGenres.count <= DashboardStore.maxGenreSegments {
            visibleGenres = fullGenres
        } else {
            let unknownGenres = fullGenres.filter(\.isUnknown)
            let knownGenres = fullGenres.filter { !$0.isUnknown }
            let knownLimit = unknownGenres.isEmpty
                ? DashboardStore.maxGenreSegments - 1
                : DashboardStore.maxGenreSegments - 2
            let pickedKnown = Array(knownGenres.prefix(knownLimit))
            let picked = (pickedKnown + unknownGenres).sorted { lhs, rhs in
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                return lhs.name < rhs.name
            }
            let pickedKeys = Set(picked.map(\.key))
            let rest = fullGenres.filter { !pickedKeys.contains($0.key) }
            let restMs = SafeMath.sum(rest.map(\.milliseconds)) ?? Int64.max
            let restWindowMs = SafeMath.sum(rest.map(\.windowMilliseconds)) ?? Int64.max
            otherMemberCount = rest.count
            if rest.isEmpty {
                visibleGenres = picked
            } else {
                let other = GenreStat(
                    index: -1,
                    key: "genre:other",
                    name: "Other",
                    milliseconds: restMs,
                    minutes: FormatSupport.roundedMinutes(milliseconds: restMs),
                    share: Double(restMs) / filteredDenom,
                    windowMilliseconds: restWindowMs,
                    windowMinutes: FormatSupport.roundedMinutes(milliseconds: restWindowMs),
                    shareOfWindowGenre: restWindowMs > 0 ? Double(restMs) / Double(restWindowMs) : 0,
                    isOther: true,
                    isUnknown: false,
                    memberCount: rest.count
                )
                visibleGenres = picked + [other]
            }
        }
        return HomeGenreBreakdown(
            items: visibleGenres,
            totalMilliseconds: expected,
            otherMemberCount: otherMemberCount
        )
    }
}
