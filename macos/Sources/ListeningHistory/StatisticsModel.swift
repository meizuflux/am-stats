import Foundation

// MARK: - Private sibling statistics handoff

/// Shared statistics handoff at `analysis/local/statistics.json` beside
/// `dashboard.json`. Aggregates come from Daily Tracks audio and exclude
/// explicit Apple radio stations.
struct StatisticsArchive: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let through: String
    let periods: [StatisticsPeriod]
    private let isNormalized: Bool

    init(schemaVersion: Int, through: String, periods: [StatisticsPeriod], isNormalized: Bool = false) {
        self.schemaVersion = schemaVersion
        self.through = through
        self.periods = periods
        self.isNormalized = isNormalized
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, through, periods
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        through = try container.decode(String.self, forKey: .through)
        periods = try container.decode([StatisticsPeriod].self, forKey: .periods)
        isNormalized = false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(through, forKey: .through)
        try container.encode(periods, forKey: .periods)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion && lhs.through == rhs.through && lhs.periods == rhs.periods
    }

    static let fileName = "statistics.json"
    static let maximumRankCount = 100

    /// Loads and validates sibling statistics only when the handoff path is
    /// the expected `dashboard.json`. Returns nil for missing or invalid data.
    static func load(beside path: String?) -> Self? {
        guard let path, URL(fileURLWithPath: path).lastPathComponent == "dashboard.json" else { return nil }
        let file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: file),
              let archive = decode(data),
              HandoffContract.throughCompatibleWithDashboard(archive.through, besideDashboardPath: path) else { return nil }
        return archive
    }

    /// Loads and normalizes sibling statistics off the main actor, reusing
    /// the cached archive when path, modification date, and size are unchanged.
    static func loadPrepared(beside path: String?) async -> StatisticsArchive? {
        guard let path, URL(fileURLWithPath: path).lastPathComponent == "dashboard.json" else { return nil }
        let file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(fileName)
        return await StatisticsLoadCache.shared.load(fileURL: file)
    }

    static func decode(_ data: Data) -> Self? {
        guard let raw = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return normalized(raw)
    }

    /// Validates the v1 contract and keeps the top 100 ranks per list,
    /// ordered by plays, then milliseconds, then name.
    static func normalized(_ archive: Self) -> Self? {
        if archive.isNormalized { return archive }
        guard archive.schemaVersion == 1,
              let throughDay = CivilDate.parseISO(archive.through),
              CivilDate.isSupported(throughDay),
              !archive.periods.isEmpty else { return nil }
        var keys = Set<String>()
        var periods: [StatisticsPeriod] = []
        for period in archive.periods {
            guard keys.insert(period.key).inserted,
                  let first = CivilDate.parseISO(period.firstDay),
                  let last = CivilDate.parseISO(period.lastDay),
                  CivilDate.isSupported(first), CivilDate.isSupported(last),
                  first.dayNumber <= last.dayNumber,
                  last.dayNumber <= throughDay.dayNumber,
                  period.plays >= 0, period.skips >= 0,
                  period.milliseconds >= 0, period.activeDays >= 0,
                  validKey(period.key, firstDay: first),
                  period.artists.allSatisfy(validRank),
                  period.songs.allSatisfy(validRank) else { return nil }
            periods.append(StatisticsPeriod(
                key: period.key,
                firstDay: period.firstDay,
                lastDay: period.lastDay,
                plays: period.plays,
                skips: period.skips,
                milliseconds: period.milliseconds,
                activeDays: period.activeDays,
                artists: topRanks(period.artists),
                songs: topRanks(period.songs)
            ))
        }
        let ordered = periods.sorted { lhs, rhs in
            let lAll = lhs.key == "all", rAll = rhs.key == "all"
            if lAll != rAll { return lAll }
            if lhs.firstDay != rhs.firstDay { return lhs.firstDay < rhs.firstDay }
            if lhs.lastDay != rhs.lastDay { return lhs.lastDay < rhs.lastDay }
            return lhs.key < rhs.key
        }
        return Self(schemaVersion: 1, through: archive.through, periods: ordered, isNormalized: true)
    }

    private static func validKey(_ key: String, firstDay: CivilDate) -> Bool {
        if key == "all" { return true }
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 1 {
            guard key.count == 4, let year = Int(key), year == firstDay.year else { return false }
            return true
        }
        if parts.count == 2 {
            guard key.count == 7, let year = Int(parts[0]), let month = Int(parts[1]),
                  (1...12).contains(month), year == firstDay.year, month == firstDay.month else { return false }
            return true
        }
        return false
    }

    private static func validRank(_ rank: StatisticsRank) -> Bool {
        !rank.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            HandoffContract.isCleanText(rank.name) &&
            rank.plays >= 0 && rank.skips >= 0 && rank.milliseconds >= 0
    }

    static func topRanks(_ ranks: [StatisticsRank], limit: Int = maximumRankCount) -> [StatisticsRank] {
        Array(ranks.sorted(by: StatisticsPresentation.rankOrder).prefix(max(0, limit)))
    }
}

struct StatisticsPeriod: Codable, Sendable, Equatable {
    let key: String // "all", "YYYY" or "YYYY-MM"
    let firstDay: String
    let lastDay: String
    let plays: Int
    let skips: Int
    let milliseconds: Int64
    let activeDays: Int
    let artists: [StatisticsRank]
    let songs: [StatisticsRank]
}

struct StatisticsRank: Codable, Sendable, Equatable {
    let name: String
    let plays: Int
    let skips: Int
    let milliseconds: Int64
}

// MARK: - Presentation and sorting

enum StatisticsSort: Int, CaseIterable, Sendable {
    case plays = 0
    case time = 1
    case skips = 2
    case name = 3

    var title: String {
        switch self {
        case .plays: return "Plays"
        case .time: return "Time"
        case .skips: return "Skips"
        case .name: return "Name"
        }
    }
}

enum StatisticsPresentation {
    static func periodTitle(for key: String) -> String {
        if key == "all" { return "All time" }
        return InsightPresentation.periodTitle(for: key)
    }

    static func rangeLabel(for period: StatisticsPeriod) -> String {
        guard let first = CivilDate.parseISO(period.firstDay),
              let last = CivilDate.parseISO(period.lastDay),
              first.dayNumber <= last.dayNumber else {
            return "\(period.firstDay) – \(period.lastDay)"
        }
        return TimeRange.rangeLabel(start: first, end: last)
    }

    /// Baseline ranking used when trimming each list to the top 100.
    static func rankOrder(_ lhs: StatisticsRank, _ rhs: StatisticsRank) -> Bool {
        if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
        if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        if lhs.skips != rhs.skips { return lhs.skips > rhs.skips }
        return false
    }

    /// Sorts only within an already-trimmed displayed list. Play order keeps
    /// the canonical top-100 ranking; other orders are deterministic ties.
    static func sort(_ ranks: [StatisticsRank], by sort: StatisticsSort) -> [StatisticsRank] {
        switch sort {
        case .plays:
            return ranks.sorted(by: rankOrder)
        case .time:
            return ranks.sorted { lhs, rhs in
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.skips > rhs.skips
            }
        case .skips:
            return ranks.sorted { lhs, rhs in
                if lhs.skips != rhs.skips { return lhs.skips > rhs.skips }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                return lhs.name < rhs.name
            }
        case .name:
            return ranks.sorted { lhs, rhs in
                let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if order != .orderedSame { return order == .orderedAscending }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                return lhs.milliseconds > rhs.milliseconds
            }
        }
    }

    static func sourceSummary(sourcePath: String?, through: String, periodCount: Int) -> String {
        let throughText = CivilDate.parseISO(through)?.monthDayYear ?? through
        let periods = "\(periodCount) \(periodCount == 1 ? "period" : "periods")"
        if let sourcePath, URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" {
            return "Source · \(StatisticsArchive.fileName) beside dashboard.json · through \(throughText) · \(periods)"
        }
        return "Source · \(StatisticsArchive.fileName) · through \(throughText) · \(periods)"
    }
}

/// Caches normalized `statistics.json` keyed by path, modification date, byte
/// size, and inode so revisiting Statistics avoids redundant decoding while
/// atomic replacement, missing, or corrupt files clear the single entry.
actor StatisticsLoadCache {
    static let shared = StatisticsLoadCache()

    struct CacheKey: Equatable, Sendable {
        let path: String
        let modifiedAt: Date?
        let fileSize: UInt64?
        let fileNumber: UInt64?
    }

    private var cachedKey: CacheKey?
    private var cachedArchive: StatisticsArchive?
    var cachedEntryCount: Int { cachedArchive == nil ? 0 : 1 }

    func clear() {
        cachedKey = nil
        cachedArchive = nil
    }

    private func cacheKey(for fileURL: URL) -> CacheKey? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path) else { return nil }
        return CacheKey(
            path: fileURL.path,
            modifiedAt: attrs[.modificationDate] as? Date,
            fileSize: attrs[.size] as? UInt64,
            fileNumber: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }

    func load(fileURL: URL) async -> StatisticsArchive? {
        await load(fileURL: fileURL, attempt: 0)
    }

    private func load(fileURL: URL, attempt: Int) async -> StatisticsArchive? {
        if Task.isCancelled { return nil }
        guard let key = cacheKey(for: fileURL) else {
            cachedKey = nil
            cachedArchive = nil
            return nil
        }
        if key == cachedKey, let cachedArchive {
            return cachedArchive
        }
        if cachedKey != key {
            cachedKey = nil
            cachedArchive = nil
        }
        let task = Task.detached(priority: .userInitiated) { () -> StatisticsArchive? in
            if Task.isCancelled { return nil }
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            if Task.isCancelled { return nil }
            guard let decoded = StatisticsArchive.decode(data),
                  HandoffContract.throughCompatibleWithDashboard(decoded.through, inDirectoryOf: fileURL) else { return nil }
            return decoded
        }
        let decoded = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if Task.isCancelled { return nil }
        guard let currentKey = cacheKey(for: fileURL) else {
            cachedKey = nil
            cachedArchive = nil
            return nil
        }
        if currentKey != key {
            if attempt < 2 {
                return await load(fileURL: fileURL, attempt: attempt + 1)
            }
            return decoded
        }
        if let decoded {
            cachedKey = key
            cachedArchive = decoded
        } else {
            cachedKey = nil
            cachedArchive = nil
        }
        return decoded
    }
}
