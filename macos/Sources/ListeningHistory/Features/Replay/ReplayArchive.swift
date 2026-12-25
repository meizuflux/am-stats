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
    /// Additive album playback-context breakdown. Missing or null means the
    /// breakdown is unavailable (for example in legacy archives); zero means
    /// the context was observed with no time. `milliseconds` remains the
    /// all-context ranking total.
    let albumContextMilliseconds: Int64?
    let unknownContextMilliseconds: Int64?

    init(
        name: String,
        milliseconds: Int64,
        plays: Int?,
        albumContextMilliseconds: Int64? = nil,
        unknownContextMilliseconds: Int64? = nil
    ) {
        self.name = name
        self.milliseconds = milliseconds
        self.plays = plays
        self.albumContextMilliseconds = albumContextMilliseconds
        self.unknownContextMilliseconds = unknownContextMilliseconds
    }

    private enum CodingKeys: String, CodingKey {
        case name, milliseconds, plays, albumContextMilliseconds, unknownContextMilliseconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        milliseconds = try container.decode(Int64.self, forKey: .milliseconds)
        plays = try container.decodeIfPresent(Int.self, forKey: .plays)
        let album = try? container.decodeIfPresent(Int64.self, forKey: .albumContextMilliseconds)
        let unknown = try? container.decodeIfPresent(Int64.self, forKey: .unknownContextMilliseconds)
        let clean = ReplayRank.sanitizedContexts(milliseconds: milliseconds, album: album, unknown: unknown)
        albumContextMilliseconds = clean.album
        unknownContextMilliseconds = clean.unknown
    }

    /// Invalid, negative, or over-total context values are treated as
    /// unavailable rather than rejecting an otherwise usable legacy archive.
    static func sanitizedContexts(
        milliseconds: Int64,
        album: Int64?,
        unknown: Int64?
    ) -> (album: Int64?, unknown: Int64?) {
        var cleanAlbum = album.flatMap { $0 >= 0 && $0 <= milliseconds ? $0 : nil }
        var cleanUnknown = unknown.flatMap { $0 >= 0 && $0 <= milliseconds ? $0 : nil }
        if let a = cleanAlbum, let u = cleanUnknown, a > milliseconds - u {
            cleanAlbum = nil
            cleanUnknown = nil
        }
        return (cleanAlbum, cleanUnknown)
    }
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
    var presentation: InsightPresentationPayload?

    init(
        id: String,
        kind: String,
        period: String,
        title: String,
        detail: String,
        evidence: String,
        score: Double,
        comparison: String?,
        presentation: InsightPresentationPayload? = nil
    ) {
        self.id = id
        self.kind = kind
        self.period = period
        self.title = title
        self.detail = detail
        self.evidence = evidence
        self.score = score
        self.comparison = comparison
        self.presentation = presentation
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, period, title, detail, evidence, score, comparison, presentation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(String.self, forKey: .kind)
        period = try container.decode(String.self, forKey: .period)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decode(String.self, forKey: .detail)
        evidence = try container.decode(String.self, forKey: .evidence)
        score = try container.decode(Double.self, forKey: .score)
        comparison = try container.decodeIfPresent(String.self, forKey: .comparison)
        // Presentation is additive and optional: old archives omit it, and a
        // malformed or future-versioned payload falls back to nil without
        // rejecting the legacy insight fields.
        if let nested = try? container.superDecoder(forKey: .presentation),
           let raw = try? InsightPresentationPayload(from: nested),
           let clean = raw.sanitized() {
            presentation = clean
        } else {
            presentation = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(period, forKey: .period)
        try container.encode(title, forKey: .title)
        try container.encode(detail, forKey: .detail)
        try container.encode(evidence, forKey: .evidence)
        try container.encode(score, forKey: .score)
        try container.encodeIfPresent(comparison, forKey: .comparison)
        try container.encodeIfPresent(presentation, forKey: .presentation)
    }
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
        guard !rank.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              HandoffContract.isCleanText(rank.name),
              rank.milliseconds >= 0,
              rank.plays.map({ $0 >= 0 }) ?? true else { return false }
        if let album = rank.albumContextMilliseconds {
            guard album >= 0, album <= rank.milliseconds else { return false }
            if let unknown = rank.unknownContextMilliseconds {
                guard unknown >= 0, album <= rank.milliseconds - unknown else { return false }
            }
        }
        if let unknown = rank.unknownContextMilliseconds {
            guard unknown >= 0, unknown <= rank.milliseconds else { return false }
        }
        return true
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
