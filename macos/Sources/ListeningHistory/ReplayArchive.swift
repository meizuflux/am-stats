import Foundation

/// Private Daily Tracks aggregates. These counters are independent of PLAY_END segments.
struct ReplayArchive: Codable, Sendable {
    let schemaVersion: Int
    let through: String
    let periods: [ReplayPeriod]
}

struct ReplayPeriod: Codable, Sendable, Equatable {
    let key: String  // YYYY or YYYY-MM
    let firstDay, lastDay: String
    let partial: Bool
    let milliseconds: Int64
    let plays, skips, activeDays, artistCount, songCount: Int
    let streakDays: Int
    let streakStart, streakEnd: String?
    let artists, songs, albums, genres: [ReplayRank]
    let daily: [ReplayDay]
    let genreMilliseconds: Int64
}

struct ReplayDay: Codable, Sendable, Equatable {
    let date: String
    let milliseconds: Int64
    let plays: Int
}

struct ReplayRank: Codable, Sendable, Equatable {
    let name: String
    let milliseconds: Int64
    let plays: Int?
}

struct InsightArchive: Codable, Sendable {
    let schemaVersion: Int
    let through: String
    let insights: [ListeningInsight]
}

struct ListeningInsight: Codable, Sendable {
    let id, kind, period, title, detail, evidence: String
    let score: Double
    let comparison: String?
}

extension ReplayArchive {
    /// True when `insights.json` exists beside the dashboard, decodes as
    /// schema version 1, and matches the Replay archive's through date.
    /// Distinguishes a valid empty insights file ("no ranked insights yet")
    /// from corrupt/unreadable JSON.
    static func insightsFileIsReadable(beside path: String?, matchingThrough through: String) -> Bool {
        guard let path, URL(fileURLWithPath: path).lastPathComponent == "dashboard.json" else { return false }
        let file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("insights.json")
        guard let data = try? Data(contentsOf: file),
              let archive = try? JSONDecoder().decode(InsightArchive.self, from: data) else { return false }
        return archive.schemaVersion == 1 && archive.through == through
            && HandoffContract.throughCompatibleWithDashboard(archive.through, besideDashboardPath: path)
    }

    static func load(beside path: String?) -> Self? {
        guard let path, URL(fileURLWithPath: path).lastPathComponent == "dashboard.json" else { return nil }
        let file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("replay.json")
        guard let data = try? Data(contentsOf: file),
              let archive = try? JSONDecoder().decode(Self.self, from: data),
              HandoffContract.throughCompatibleWithDashboard(archive.through, besideDashboardPath: path) else { return nil }
        return validated(archive)
    }

    /// Validates schema, dates, and non-negative counters/ranks. Returns nil for
    /// any invalid or overflowing archive so the UI falls back to a missing state.
    static func validated(_ archive: Self) -> Self? {
        guard archive.schemaVersion == 1, !archive.periods.isEmpty,
              let throughDay = CivilDate.parseISO(archive.through),
              CivilDate.isSupported(throughDay),
              Set(archive.periods.map(\.key)).count == archive.periods.count else { return nil }
        for period in archive.periods {
            guard validPeriodKey(period.key),
                  let first = CivilDate.parseISO(period.firstDay),
                  let last = CivilDate.parseISO(period.lastDay),
                  CivilDate.isSupported(first), CivilDate.isSupported(last),
                  first.dayNumber <= last.dayNumber,
                  last.dayNumber <= throughDay.dayNumber,
                  last.dayNumber - first.dayNumber <= CivilDate.maximumSupportedSpanDays,
                  period.milliseconds >= 0,
                  period.plays >= 0,
                  period.skips >= 0,
                  period.activeDays >= 0,
                  period.artistCount >= 0,
                  period.songCount >= 0,
                  period.streakDays >= 0,
                  period.genreMilliseconds >= 0,
                  validStreak(period),
                  period.artists.allSatisfy(validRank),
                  period.songs.allSatisfy(validRank),
                  period.albums.allSatisfy(validRank),
                  period.genres.allSatisfy(validRank),
                  period.daily.allSatisfy({ day in
                      guard let date = CivilDate.parseISO(day.date) else { return false }
                      return CivilDate.isSupported(date) &&
                          day.milliseconds >= 0 && day.plays >= 0 &&
                          first.dayNumber <= date.dayNumber && date.dayNumber <= last.dayNumber
                  }) else { return nil }
        }
        return archive
    }

    private static func validPeriodKey(_ key: String) -> Bool {
        let suffix = key.count == 4 ? "-01-01" : "-01"
        guard let date = CivilDate.parseISO(key + suffix) else { return false }
        return CivilDate.isSupported(date)
    }

    private static func validStreak(_ period: ReplayPeriod) -> Bool {
        guard period.streakStart != nil || period.streakEnd != nil else { return true }
        guard let startText = period.streakStart, let endText = period.streakEnd,
              let start = CivilDate.parseISO(startText), let end = CivilDate.parseISO(endText),
              CivilDate.isSupported(start), CivilDate.isSupported(end) else { return false }
        return start.dayNumber <= end.dayNumber
    }

    private static func validRank(_ rank: ReplayRank) -> Bool {
        !rank.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            HandoffContract.isCleanText(rank.name) &&
            rank.milliseconds >= 0 && (rank.plays.map { $0 >= 0 } ?? true)
    }

    func insights(beside path: String?) -> [ListeningInsight] {
        guard let path else { return [] }
        let file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("insights.json")
        guard let data = try? Data(contentsOf: file),
              let archive = try? JSONDecoder().decode(InsightArchive.self, from: data),
              archive.schemaVersion == 1, archive.through == through,
              HandoffContract.throughCompatibleWithDashboard(archive.through, besideDashboardPath: path) else { return [] }
        let keys = Set(periods.map(\.key))
        return archive.insights.filter { item in
            keys.contains(item.period) &&
                item.score.isFinite &&
                HandoffContract.isCleanText(item.id) &&
                HandoffContract.isCleanText(item.title) &&
                HandoffContract.isCleanText(item.detail) &&
                HandoffContract.isCleanText(item.evidence)
        }.sorted { $0.score > $1.score }
    }
}
