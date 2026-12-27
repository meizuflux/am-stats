import Foundation

// MARK: - Day detail models and database snapshot

/// Per-day title-level rows from `listening.duckdb` (`day_detail` plus
/// `day_play_coverage`). Missing fields stay `nil` and are never coerced to
/// placeholder strings. The Codable decoder remains for isolated fixture tests.
struct DayPlayCoverage: Codable, Sendable, Equatable {
    let available: Bool?
    let through: String?
    let matchedDayRows: Int?
    let unmatchedDayRows: Int?
    let ambiguousKeys: Int?
    let unavailableReason: String?
}

struct DayDetailDocument: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let days: [String: [DayDetailRow]]
    let playCoverage: DayPlayCoverage?

    init(schemaVersion: Int, days: [String: [DayDetailRow]], playCoverage: DayPlayCoverage? = nil) {
        self.schemaVersion = schemaVersion
        self.days = days
        self.playCoverage = playCoverage
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, days, playCoverage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        days = try container.decode([String: [DayDetailRow]].self, forKey: .days)
        playCoverage = try container.decodeIfPresent(DayPlayCoverage.self, forKey: .playCoverage)
    }
}

struct DayDetailRow: Codable, Sendable, Equatable {
    let title: String?
    let album: String?
    let artist: String?
    let genre: String?
    let reason: String?
    let milliseconds: Int64
    /// Optional Daily Tracks exact-counter enrichment. `nil` means no
    /// unambiguous match for that date/song (not zero plays).
    let plays: Int?
    let skips: Int?
    let playSource: String?

    init(
        title: String?,
        album: String?,
        artist: String?,
        genre: String?,
        reason: String?,
        milliseconds: Int64,
        plays: Int? = nil,
        skips: Int? = nil,
        playSource: String? = nil
    ) {
        self.title = title
        self.album = album
        self.artist = artist
        self.genre = genre
        self.reason = reason
        self.milliseconds = milliseconds
        self.plays = plays
        self.skips = skips
        self.playSource = playSource
    }
}

/// Read-only snapshot of day detail rows, loaded from `listening.duckdb` for
/// runtime callers or constructed in memory by focused tests.
struct DayDetailArchive: Sendable, Equatable {
    static let fileName = "days.json"

    let days: [String: [DayDetailRow]]
    let playCoverage: DayPlayCoverage?

    init(days: [String: [DayDetailRow]], playCoverage: DayPlayCoverage? = nil) {
        self.days = days
        self.playCoverage = playCoverage
    }

    /// Loads all day-detail rows from `listening.duckdb` (direct URL or sibling
    /// of a legacy dashboard fixture). Explicit standalone JSON fixtures without
    /// a database keep their isolated sibling `days.json`; database snapshots
    /// never fall back to JSON when the table is absent or invalid.
    static func load(beside sourcePath: String?) -> DayDetailArchive? {
        if let url = ListeningDatabaseLocation.url(beside: sourcePath) {
            return try? DayDetailDatabaseReader.readAll(at: url)
        }
        guard let file = ListeningDatabaseLocation.standaloneReport(named: fileName, beside: sourcePath) else {
            return nil
        }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> DayDetailArchive? {
        let decoder = JSONDecoder()
        guard let document = try? decoder.decode(DayDetailDocument.self, from: data),
              document.schemaVersion == 1 else {
            return nil
        }
        for (dateKey, rows) in document.days {
            guard CivilDate.parseISO(dateKey) != nil else { return nil }
            var dayTotal: Int64 = 0
            for row in rows {
                guard row.milliseconds > 0 else { return nil }
                if !isCleanOptionalString(row.title)
                    || !isCleanOptionalString(row.album)
                    || !isCleanOptionalString(row.artist)
                    || !isCleanOptionalString(row.genre)
                    || !isCleanOptionalString(row.reason)
                    || !isCleanOptionalString(row.playSource) {
                    return nil
                }
                if let plays = row.plays, plays < 0 { return nil }
                if let skips = row.skips, skips < 0 { return nil }
                guard let next = SafeMath.adding(dayTotal, row.milliseconds) else { return nil }
                dayTotal = next
            }
        }
        if let coverage = document.playCoverage,
           let through = coverage.through, !through.isEmpty,
           CivilDate.parseISO(through) == nil {
            return nil
        }
        return DayDetailArchive(days: document.days, playCoverage: document.playCoverage)
    }

    private static func isCleanOptionalString(_ value: String?) -> Bool {
        guard let value else { return true }
        return !value.utf8.contains { $0 == 0 || $0 == 10 || $0 == 13 }
    }

    func rows(for isoDay: String) -> [DayDetailRow]? {
        days[isoDay]
    }
}
