import DuckDB
import Foundation

struct HomeGenreBreakdown: Equatable, Sendable {
    let items: [GenreStat]
    let totalMilliseconds: Int64
    let otherMemberCount: Int
}

enum HomeDashboardReader {
    static func decode(_ result: ResultSet) throws -> [DashboardRow] {
        let dates = result[0].cast(to: String.self)
        let artists = result[1].cast(to: String.self)
        let genres = result[2].cast(to: String.self)
        let durations = result[3].cast(to: Int64.self)
        var rows: [DashboardRow] = []
        rows.reserveCapacity(durations.count)
        for (offset, duration) in durations.enumerated() {
            let i = DBInt(offset)
            guard let date = dates[i], let duration else {
                throw ListeningDatabaseError.invalidDatabase
            }
            rows.append(DashboardRow(
                date: date, artist: artists[i], genre: genres[i], milliseconds: duration
            ))
        }
        return rows
    }

    private struct GenreKey: Hashable {
        let name: String?
    }

    private struct GenreAccumulator {
        let index: Int
        let name: String
        let isUnknown: Bool
        var windowMilliseconds: Int64 = 0
        var filteredMilliseconds: Int64 = 0
    }

    /// Queries global genres from `v_fact_genres` (additive) and artist-scoped
    /// genres directly in DuckDB via `v_song_artist_facts` (or `v_activity` for
    /// unassigned rows), avoiding Swift display-name equality checks.
    static func genres(
        session: ListeningDatabase.Session, request: HomeDatabaseRequest, current: ListeningSummary
    ) throws -> HomeGenreBreakdown? {
        guard current.activityCoverage != .none, let expected = current.durationMilliseconds,
              CivilDate.parseISO(request.startDate) != nil,
              CivilDate.parseISO(request.endDate) != nil else { return nil }

        func genreName(for raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        let windowResult = try ListeningDatabase.statement(session.connection, """
            SELECT genre, CAST(SUM(activity_ms) AS BIGINT)
            FROM v_fact_genres
            WHERE basis = 'local'
              AND day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
              AND activity_ms IS NOT NULL
            GROUP BY genre
            ORDER BY genre NULLS LAST
            """, [request.startDate, request.endDate])

        var accumulators: [GenreKey: GenreAccumulator] = [:]
        var nextIndex = 0
        let wGenres = windowResult[0].cast(to: String.self)
        let wTotals = windowResult[1].cast(to: Int64.self)
        for index in 0..<windowResult.rowCount {
            let i = DBInt(index)
            guard let total = wTotals[i], total > 0 else { continue }
            let key = GenreKey(name: genreName(for: wGenres[i]))
            if var existing = accumulators[key] {
                existing.windowMilliseconds = SafeMath.saturatingAdd(existing.windowMilliseconds, total)
                accumulators[key] = existing
            } else {
                accumulators[key] = GenreAccumulator(
                    index: nextIndex,
                    name: key.name ?? "Unknown genre",
                    isUnknown: key.name == nil,
                    windowMilliseconds: total,
                    filteredMilliseconds: 0
                )
                nextIndex += 1
            }
        }

        let artistScope = try ListeningDatabase.resolveArtistScope(
            connection: session.connection,
            for: request.currentQuery
        )
        switch artistScope {
        case .all:
            for key in Array(accumulators.keys) {
                guard var entry = accumulators[key] else { continue }
                entry.filteredMilliseconds = entry.windowMilliseconds
                accumulators[key] = entry
            }
        case .ids(let ids):
            let scopedSQL: String
            if ids.count == 1 {
                scopedSQL = """
                    SELECT genre, CAST(SUM(activity_ms) AS BIGINT)
                    FROM v_song_artist_facts
                    WHERE basis = 'local'
                      AND day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      AND artist_id IN (\(ListeningDatabase.idListSQL(ids)))
                      AND activity_ms IS NOT NULL
                    GROUP BY genre
                    """
            } else {
                scopedSQL = """
                    SELECT a.resolved_genre, CAST(SUM(a.duration_ms) AS BIGINT)
                    FROM v_activity a
                    WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                      \(ListeningDatabase.artistJoinClause(for: .ids(ids), rowIDColumn: "a.event_id"))
                    GROUP BY a.resolved_genre
                    """
            }
            let scopedResult = try ListeningDatabase.statement(session.connection, scopedSQL, [request.startDate, request.endDate])
            let sGenres = scopedResult[0].cast(to: String.self)
            let sTotals = scopedResult[1].cast(to: Int64.self)
            for index in 0..<scopedResult.rowCount {
                let i = DBInt(index)
                guard let total = sTotals[i], total > 0 else { continue }
                let key = GenreKey(name: genreName(for: sGenres[i]))
                if var existing = accumulators[key] {
                    existing.filteredMilliseconds = SafeMath.saturatingAdd(existing.filteredMilliseconds, total)
                    accumulators[key] = existing
                } else {
                    accumulators[key] = GenreAccumulator(
                        index: nextIndex,
                        name: key.name ?? "Unknown genre",
                        isUnknown: key.name == nil,
                        windowMilliseconds: total,
                        filteredMilliseconds: total
                    )
                    nextIndex += 1
                }
            }
        case .unknown:
            let unknownResult = try ListeningDatabase.statement(session.connection, """
                SELECT a.resolved_genre, CAST(SUM(a.duration_ms) AS BIGINT)
                FROM v_activity a
                LEFT JOIN observations o ON o.row_id = a.event_id
                WHERE a.local_day BETWEEN CAST(? AS DATE) AND CAST(? AS DATE)
                  \(ListeningDatabase.artistJoinClause(for: .unknown, rowIDColumn: "a.event_id", obsJoinAlias: "o"))
                GROUP BY a.resolved_genre
                """, [request.startDate, request.endDate])
            let uGenres = unknownResult[0].cast(to: String.self)
            let uTotals = unknownResult[1].cast(to: Int64.self)
            for index in 0..<unknownResult.rowCount {
                let i = DBInt(index)
                guard let total = uTotals[i], total > 0 else { continue }
                let key = GenreKey(name: genreName(for: uGenres[i]))
                if var existing = accumulators[key] {
                    existing.filteredMilliseconds = SafeMath.saturatingAdd(existing.filteredMilliseconds, total)
                    accumulators[key] = existing
                } else {
                    accumulators[key] = GenreAccumulator(
                        index: nextIndex,
                        name: key.name ?? "Unknown genre",
                        isUnknown: key.name == nil,
                        windowMilliseconds: total,
                        filteredMilliseconds: total
                    )
                    nextIndex += 1
                }
            }
        case .unmatched:
            break
        }

        var filteredTotal: Int64 = 0
        for accumulator in accumulators.values {
            filteredTotal = SafeMath.saturatingAdd(filteredTotal, accumulator.filteredMilliseconds)
        }
        guard filteredTotal == expected else { throw ListeningDatabaseError.invalidDatabase }
        return makeBreakdown(accumulators: Array(accumulators.values), totalMilliseconds: expected)
    }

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