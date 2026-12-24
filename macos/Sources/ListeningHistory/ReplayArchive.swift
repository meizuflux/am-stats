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
    static func load(beside path: String?) -> Self? {
        guard let path, URL(fileURLWithPath: path).lastPathComponent == "dashboard.json" else { return nil }
        let file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("replay.json")
        guard let data = try? Data(contentsOf: file),
              let archive = try? JSONDecoder().decode(Self.self, from: data),
              archive.schemaVersion == 1, !archive.periods.isEmpty,
              CivilDate.parseISO(archive.through) != nil,
              Set(archive.periods.map(\.key)).count == archive.periods.count,
              archive.periods.allSatisfy({ period in
                  let suffix = period.key.count == 4 ? "-01-01" : "-01"
                  return CivilDate.parseISO(period.key + suffix) != nil &&
                      period.milliseconds >= 0 && period.plays >= 0 &&
                      CivilDate.parseISO(period.firstDay) != nil &&
                      CivilDate.parseISO(period.lastDay) != nil &&
                      period.firstDay <= period.lastDay && period.lastDay <= archive.through
              }) else { return nil }
        return archive
    }

    func insights(beside path: String?) -> [ListeningInsight] {
        guard let path else { return [] }
        let file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("insights.json")
        guard let data = try? Data(contentsOf: file),
              let archive = try? JSONDecoder().decode(InsightArchive.self, from: data),
              archive.schemaVersion == 1, archive.through == through else { return [] }
        let keys = Set(periods.map(\.key))
        return archive.insights.filter { keys.contains($0.period) }.sorted { $0.score > $1.score }
    }
}
