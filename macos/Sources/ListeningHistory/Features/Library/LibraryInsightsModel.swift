import Foundation

// MARK: - Contract

struct LibraryCountByYear: Codable, Equatable, Sendable {
    let year: String
    let count: Int
}

struct LibraryCountByMonth: Codable, Equatable, Sendable {
    let month: String
    let count: Int
}

struct LibraryTypeCount: Codable, Equatable, Sendable {
    let type: String
    let count: Int
}

struct LibrarySummary: Codable, Equatable, Sendable {
    let tracks: Int
    let albums: Int
    let artists: Int
    let playlists: Int
    let importedTracks: Int
    let favoritePlaylists: Int
    let favorites: Int
    let tracksInPlaylists: Int
    let tracksInNoPlaylist: Int
    let playlistOnlyTracks: Int
    let playlistItemReferences: Int
    let playlistsWithItems: Int
}

struct LibraryAdditions: Codable, Equatable, Sendable {
    let tracksByYear: [LibraryCountByYear]
    let tracksByMonth: [LibraryCountByMonth]
    let albumsByYear: [LibraryCountByYear]
    let albumsByMonth: [LibraryCountByMonth]
    let artistsByYear: [LibraryCountByYear]
    let playlistsByYear: [LibraryCountByYear]
    let playlistsByMonth: [LibraryCountByMonth]
    let earliestTrackAdded: String?
    let latestTrackAdded: String?
    let earliestAlbumAdded: String?
    let latestAlbumAdded: String?
}

struct LibraryPlaylistHighlight: Codable, Equatable, Sendable {
    let title: String
    let trackCount: Int
    let addedDate: String?
    let lastPlayedDate: String?
    let isFavorite: Bool
    let isShared: Bool
    let listenedMs: Int?
    let representativeSongID: String?
    let representativeTitle: String?
    let representativeArtist: String?
    var artworkKey: String? = nil

    init(
        title: String,
        trackCount: Int,
        addedDate: String?,
        lastPlayedDate: String?,
        isFavorite: Bool,
        isShared: Bool,
        listenedMs: Int? = nil,
        representativeSongID: String? = nil,
        representativeTitle: String? = nil,
        representativeArtist: String? = nil
    ) {
        self.title = title
        self.trackCount = trackCount
        self.addedDate = addedDate
        self.lastPlayedDate = lastPlayedDate
        self.isFavorite = isFavorite
        self.isShared = isShared
        self.listenedMs = listenedMs
        self.representativeSongID = representativeSongID
        self.representativeTitle = representativeTitle
        self.representativeArtist = representativeArtist
    }
}

struct LibraryRecentPlaylist: Codable, Equatable, Sendable {
    var artworkKey: String? = nil
    let title: String
    let addedDate: String
    let trackCount: Int
}

struct LibraryPlaylists: Codable, Equatable, Sendable {
    let total: Int
    let withItems: Int
    let totalItems: Int
    let averageItems: Double
    let byType: [LibraryTypeCount]
    let largest: [LibraryPlaylistHighlight]
    let recentlyAdded: [LibraryRecentPlaylist]
    let topByPlayTime: [LibraryPlaylistHighlight]?
}

struct LibraryFavorites: Codable, Equatable, Sendable {
    let total: Int
    let byType: [LibraryTypeCount]
    let byYear: [LibraryCountByYear]
    let byMonth: [LibraryCountByMonth]
}

struct LibraryActivityYear: Codable, Equatable, Sendable {
    let year: String
    let activityEvents: Int
    let addedTracks: Int
    let removedTracks: Int
    let addedPlaylists: Int
    let removedPlaylists: Int
}

struct LibraryActivityMonth: Codable, Equatable, Sendable {
    let month: String
    let activityEvents: Int
    let addedTracks: Int
    let removedTracks: Int
    let addedPlaylists: Int
    let removedPlaylists: Int
}

struct LibraryActivity: Codable, Equatable, Sendable {
    let byYear: [LibraryActivityYear]
    let byMonth: [LibraryActivityMonth]
    let firstDate: String?
    let lastDate: String?
    let transactionTypes: [LibraryTypeCount]
    let addedTracks: Int
    let removedTracks: Int
    let addedPlaylists: Int
    let removedPlaylists: Int
}

struct LibraryListeningArtist: Codable, Equatable, Sendable {
    let name: String
    let listenedMs: Int
}

struct LibraryListening: Codable, Equatable, Sendable {
    let inLibraryMs: Int
    let notInLibraryMs: Int
    let inLibraryShare: Double
    let topArtists: [LibraryListeningArtist]
    let libraryTracksPlayed: Int
    let libraryTracksUnplayed: Int
}

struct LibraryInsights: Codable, Equatable, Sendable {
    static let fileName = "library_insights.json"

    let schemaVersion: Int
    let throughDate: String?
    let summary: LibrarySummary
    let additions: LibraryAdditions
    let playlists: LibraryPlaylists
    let favorites: LibraryFavorites
    let activity: LibraryActivity
    let listening: LibraryListening
    let limitations: [String]
    let extended: LibraryExtendedInsights?

    /// Loads library data from `listening.duckdb` (direct URL or sibling of a
    /// legacy dashboard fixture). Explicit standalone dashboard fixtures may
    /// still resolve a sibling `library_insights.json` when no database is present.
    static func load(beside snapshotPath: String?) -> LibraryInsights? {
        guard let snapshotPath, !snapshotPath.isEmpty else { return nil }
        if let database = FeatureDatabaseLocation.url(for: snapshotPath) {
            return try? LibraryDatabaseReader.read(database)
        }
        guard FormatSupport.isDashboardPath(snapshotPath) else { return nil }
        let directory = URL(fileURLWithPath: snapshotPath).deletingLastPathComponent()
        guard !SnapshotGeneration.isGeneration(directory) else { return nil }
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> LibraryInsights? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              hasRequiredShape(object),
              let decoded = try? JSONDecoder().decode(LibraryInsights.self, from: data) else {
            return nil
        }
        return normalized(decoded)
    }

    /// Validates schema version 1, finite non-negative counts, shares in 0...1,
    /// and non-empty identifiers/labels. Fully empty libraries remain valid.
    static func normalized(_ insights: LibraryInsights) -> LibraryInsights? {
        guard insights.schemaVersion == 1 else { return nil }
        if let throughDate = insights.throughDate, !isNonEmpty(throughDate) { return nil }

        let s = insights.summary
        let summaryValues = [
            s.tracks, s.albums, s.artists, s.playlists, s.importedTracks,
            s.favoritePlaylists, s.favorites, s.tracksInPlaylists, s.tracksInNoPlaylist,
            s.playlistOnlyTracks, s.playlistItemReferences, s.playlistsWithItems
        ]
        guard summaryValues.allSatisfy({ $0 >= 0 }) else { return nil }

        let a = insights.additions
        guard validYears(a.tracksByYear), validMonths(a.tracksByMonth),
              validYears(a.albumsByYear), validMonths(a.albumsByMonth),
              validYears(a.artistsByYear),
              validYears(a.playlistsByYear), validMonths(a.playlistsByMonth),
              optionalText(a.earliestTrackAdded), optionalText(a.latestTrackAdded),
              optionalText(a.earliestAlbumAdded), optionalText(a.latestAlbumAdded) else {
            return nil
        }

        let p = insights.playlists
        guard p.total >= 0, p.withItems >= 0, p.totalItems >= 0,
              p.averageItems.isFinite, p.averageItems >= 0,
              validTypes(p.byType),
              p.largest.allSatisfy({
                  isNonEmpty($0.title)
                      && $0.trackCount >= 0
                      && optionalText($0.addedDate)
                      && optionalText($0.lastPlayedDate)
              }),
              p.recentlyAdded.allSatisfy({
                  isNonEmpty($0.title) && isNonEmpty($0.addedDate) && $0.trackCount >= 0
              }) else {
            return nil
        }

        let f = insights.favorites
        guard f.total >= 0, validTypes(f.byType), validYears(f.byYear),
              validMonths(f.byMonth) else { return nil }

        let act = insights.activity
        let yearlyTrackAdded = act.byYear.reduce(0) { $0 + $1.addedTracks }
        let yearlyTrackRemoved = act.byYear.reduce(0) { $0 + $1.removedTracks }
        let yearlyPlaylistAdded = act.byYear.reduce(0) { $0 + $1.addedPlaylists }
        let yearlyPlaylistRemoved = act.byYear.reduce(0) { $0 + $1.removedPlaylists }
        guard act.byYear.allSatisfy({
            isNonEmpty($0.year)
                && $0.activityEvents >= 0 && $0.addedTracks >= 0 && $0.removedTracks >= 0
                && $0.addedPlaylists >= 0 && $0.removedPlaylists >= 0
        }),
              act.byMonth.allSatisfy({
                  isNonEmpty($0.month)
                      && $0.activityEvents >= 0 && $0.addedTracks >= 0 && $0.removedTracks >= 0
                      && $0.addedPlaylists >= 0 && $0.removedPlaylists >= 0
              }),
              act.addedTracks >= 0, act.removedTracks >= 0,
              act.addedPlaylists >= 0, act.removedPlaylists >= 0,
              act.addedTracks >= yearlyTrackAdded,
              act.removedTracks >= yearlyTrackRemoved,
              act.addedPlaylists >= yearlyPlaylistAdded,
              act.removedPlaylists >= yearlyPlaylistRemoved,
              optionalText(act.firstDate), optionalText(act.lastDate),
              validTypes(act.transactionTypes) else {
            return nil
        }

        let l = insights.listening
        guard l.inLibraryMs >= 0, l.notInLibraryMs >= 0,
              l.libraryTracksPlayed >= 0, l.libraryTracksUnplayed >= 0,
              l.inLibraryShare.isFinite, l.inLibraryShare >= 0, l.inLibraryShare <= 1,
              l.topArtists.allSatisfy({ isNonEmpty($0.name) && $0.listenedMs >= 0 }),
              insights.limitations.allSatisfy({ isNonEmpty($0) }) else {
            return nil
        }
        return insights
    }

    private static func validYears(_ items: [LibraryCountByYear]) -> Bool {
        items.allSatisfy { isNonEmpty($0.year) && $0.count >= 0 }
    }

    private static func validMonths(_ items: [LibraryCountByMonth]) -> Bool {
        items.allSatisfy { isNonEmpty($0.month) && $0.count >= 0 }
    }

    private static func validTypes(_ items: [LibraryTypeCount]) -> Bool {
        items.allSatisfy { isNonEmpty($0.type) && $0.count >= 0 }
    }

    private static func optionalText(_ value: String?) -> Bool {
        value.map(isNonEmpty) ?? true
    }

    private static func isNonEmpty(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Required-key validation (rejects partial documents)

    private static let rootKeys = [
        "schemaVersion", "throughDate", "summary", "additions", "playlists",
        "favorites", "activity", "listening", "limitations"
    ]
    private static let summaryKeys = [
        "tracks", "albums", "artists", "playlists", "importedTracks", "favoritePlaylists",
        "favorites", "tracksInPlaylists", "tracksInNoPlaylist", "playlistOnlyTracks",
        "playlistItemReferences", "playlistsWithItems"
    ]
    private static let additionsKeys = [
        "tracksByYear", "tracksByMonth", "albumsByYear", "albumsByMonth", "artistsByYear",
        "playlistsByYear", "playlistsByMonth",
        "earliestTrackAdded", "latestTrackAdded", "earliestAlbumAdded", "latestAlbumAdded"
    ]
    private static let yearKeys = ["year", "count"]
    private static let monthKeys = ["month", "count"]
    private static let typeKeys = ["type", "count"]
    private static let playlistsKeys = [
        "total", "withItems", "totalItems", "averageItems", "byType", "largest", "recentlyAdded"
    ]
    private static let largestKeys = [
        "title", "trackCount", "addedDate", "lastPlayedDate", "isFavorite", "isShared"
    ]
    private static let recentKeys = ["title", "addedDate", "trackCount"]
    private static let favoritesKeys = ["total", "byType", "byYear", "byMonth"]
    private static let activityKeys = [
        "byYear", "byMonth", "firstDate", "lastDate", "transactionTypes",
        "addedTracks", "removedTracks", "addedPlaylists", "removedPlaylists"
    ]
    private static let activityYearKeys = [
        "year", "activityEvents", "addedTracks", "removedTracks", "addedPlaylists", "removedPlaylists"
    ]
    private static let activityMonthKeys = [
        "month", "activityEvents", "addedTracks", "removedTracks", "addedPlaylists", "removedPlaylists"
    ]
    private static let listeningKeys = [
        "inLibraryMs", "notInLibraryMs", "inLibraryShare", "topArtists",
        "libraryTracksPlayed", "libraryTracksUnplayed"
    ]
    private static let artistKeys = ["name", "listenedMs"]

    private static func hasRequiredShape(_ object: Any) -> Bool {
        guard let root = object as? [String: Any], hasKeys(root, rootKeys),
              let summary = root["summary"] as? [String: Any], hasKeys(summary, summaryKeys),
              let additions = root["additions"] as? [String: Any], hasKeys(additions, additionsKeys),
              let playlists = root["playlists"] as? [String: Any], hasKeys(playlists, playlistsKeys),
              let favorites = root["favorites"] as? [String: Any], hasKeys(favorites, favoritesKeys),
              let activity = root["activity"] as? [String: Any], hasKeys(activity, activityKeys),
              let listening = root["listening"] as? [String: Any], hasKeys(listening, listeningKeys),
              root["limitations"] is [String] else {
            return false
        }
        return dictionaries(additions["tracksByYear"], yearKeys)
            && dictionaries(additions["tracksByMonth"], monthKeys)
            && dictionaries(additions["albumsByYear"], yearKeys)
            && dictionaries(additions["albumsByMonth"], monthKeys)
            && dictionaries(additions["artistsByYear"], yearKeys)
            && dictionaries(additions["playlistsByYear"], yearKeys)
            && dictionaries(additions["playlistsByMonth"], monthKeys)
            && dictionaries(playlists["byType"], typeKeys)
            && dictionaries(playlists["largest"], largestKeys)
            && dictionaries(playlists["recentlyAdded"], recentKeys)
            && dictionaries(favorites["byType"], typeKeys)
            && dictionaries(favorites["byYear"], yearKeys)
            && dictionaries(favorites["byMonth"], monthKeys)
            && dictionaries(activity["byYear"], activityYearKeys)
            && dictionaries(activity["byMonth"], activityMonthKeys)
            && dictionaries(activity["transactionTypes"], typeKeys)
            && dictionaries(listening["topArtists"], artistKeys)
    }

    private static func hasKeys(_ object: [String: Any], _ keys: [String]) -> Bool {
        keys.allSatisfy { object[$0] != nil }
    }

    private static func dictionaries(_ value: Any?, _ keys: [String]) -> Bool {
        guard let list = value as? [[String: Any]] else { return false }
        return list.allSatisfy { hasKeys($0, keys) }
    }
}

// MARK: - Presentation

enum LibraryGrowthMetric: Int, CaseIterable, Sendable {
    case tracks = 0
    case albums = 1
    case artists = 2
    case playlists = 3
    case favorites = 4

    var title: String {
        switch self {
        case .tracks: return "Tracks"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .playlists: return "Playlists"
        case .favorites: return "Favorites"
        }
    }

    var lowerTitle: String { title.lowercased() }
}

enum LibraryGrowthRange: Int, CaseIterable, Sendable {
    case year = 0
    case month = 1

    var title: String {
        switch self {
        case .year: return "By year"
        case .month: return "By month"
        }
    }
}

struct LibraryGrowthPoint: Equatable, Sendable {
    let key: String
    let label: String
    let count: Int
}

struct LibraryActivityChartPoint: Equatable, Sendable {
    let key: String
    let label: String
    let activityEvents: Int
    let addedTracks: Int
    let removedTracks: Int
    let addedPlaylists: Int
    let removedPlaylists: Int
}

enum LibraryInsightsPresentation {
    static let missingCommand = "just library-insights"
    static let caveat = "Overlap compares recorded listening time with recordings saved in the library. It reflects matching in this snapshot, not whether a track was liked or played from the library."

    static func formatInteger(_ value: Int) -> String {
        FormatSupport.groupedInteger(value)
    }

    static func formatCount(_ count: Int, singular: String, plural: String? = nil) -> String {
        let noun = count == 1 ? singular : (plural ?? singular + "s")
        return "\(formatInteger(count)) \(noun)"
    }

    static func formatDuration(milliseconds: Int) -> String {
        FormatSupport.formatDuration(milliseconds: Int64(max(0, milliseconds)))
    }

    static func formatShare(_ share: Double) -> String {
        FormatSupport.formatPercent(min(1, max(0, share.isFinite ? share : 0)))
    }

    static func formatDate(_ iso: String) -> String {
        let trimmed = iso.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Unknown date" }
        return CivilDate.parseISO(trimmed)?.monthDayYear ?? trimmed
    }

    static func formatOptionalDate(_ iso: String?, fallback: String = "Not recorded") -> String {
        guard let iso, !iso.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fallback
        }
        return formatDate(iso)
    }

    static func monthLabel(_ key: String) -> String {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 1, key.count == 4, Int(key) != nil { return key }
        return FormatSupport.monthLabel(key)
    }

    static func typeLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Other" }
        return trimmed
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    static func sortedYearCounts(_ items: [LibraryCountByYear]) -> [LibraryCountByYear] {
        items.sorted { lhs, rhs in
            if lhs.year != rhs.year { return lhs.year < rhs.year }
            return lhs.count < rhs.count
        }
    }

    static func sortedMonthCounts(_ items: [LibraryCountByMonth]) -> [LibraryCountByMonth] {
        items.sorted { lhs, rhs in
            if lhs.month != rhs.month { return lhs.month < rhs.month }
            return lhs.count < rhs.count
        }
    }

    static func sortedActivity(_ items: [LibraryActivityYear]) -> [LibraryActivityYear] {
        items.sorted { lhs, rhs in
            if lhs.year != rhs.year { return lhs.year < rhs.year }
            return lhs.activityEvents < rhs.activityEvents
        }
    }

    static func sortedTypes(_ items: [LibraryTypeCount]) -> [LibraryTypeCount] {
        items.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            let order = typeLabel(lhs.type).localizedCaseInsensitiveCompare(typeLabel(rhs.type))
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.type < rhs.type
        }
    }

    static func sortedTopArtists(_ items: [LibraryListeningArtist]) -> [LibraryListeningArtist] {
        items.sorted { lhs, rhs in
            if lhs.listenedMs != rhs.listenedMs { return lhs.listenedMs > rhs.listenedMs }
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.listenedMs < rhs.listenedMs
        }
    }

    static func growthPoints(
        for insights: LibraryInsights,
        metric: LibraryGrowthMetric,
        range: LibraryGrowthRange
    ) -> [LibraryGrowthPoint] {
        switch (metric, range) {
        case (.tracks, .year):
            return sortedYearCounts(insights.additions.tracksByYear).map {
                LibraryGrowthPoint(key: $0.year, label: $0.year, count: $0.count)
            }
        case (.tracks, .month):
            return sortedMonthCounts(insights.additions.tracksByMonth).map {
                LibraryGrowthPoint(key: $0.month, label: monthLabel($0.month), count: $0.count)
            }
        case (.albums, .year):
            return sortedYearCounts(insights.additions.albumsByYear).map {
                LibraryGrowthPoint(key: $0.year, label: $0.year, count: $0.count)
            }
        case (.albums, .month):
            return sortedMonthCounts(insights.additions.albumsByMonth).map {
                LibraryGrowthPoint(key: $0.month, label: monthLabel($0.month), count: $0.count)
            }
        case (.artists, .year):
            return sortedYearCounts(insights.additions.artistsByYear).map {
                LibraryGrowthPoint(key: $0.year, label: $0.year, count: $0.count)
            }
        case (.artists, .month):
            // Contract only carries artistsByYear.
            return []
        case (.playlists, .year):
            return sortedYearCounts(insights.additions.playlistsByYear).map {
                LibraryGrowthPoint(key: $0.year, label: $0.year, count: $0.count)
            }
        case (.playlists, .month):
            return sortedMonthCounts(insights.additions.playlistsByMonth).map {
                LibraryGrowthPoint(key: $0.month, label: monthLabel($0.month), count: $0.count)
            }
        case (.favorites, .year):
            return sortedYearCounts(insights.favorites.byYear).map {
                LibraryGrowthPoint(key: $0.year, label: $0.year, count: $0.count)
            }
        case (.favorites, .month):
            return sortedMonthCounts(insights.favorites.byMonth).map {
                LibraryGrowthPoint(key: $0.month, label: monthLabel($0.month), count: $0.count)
            }
        }
    }

    static func growthEmptyMessage(metric: LibraryGrowthMetric, range: LibraryGrowthRange) -> String {
        if metric == .artists && range == .month {
            return "Artist additions are reported by year only in this snapshot."
        }
        if metric == .playlists {
            return "No dated playlist additions recorded in this snapshot."
        }
        if metric == .favorites {
            return "No dated favorite changes recorded in this snapshot."
        }
        return "No \(metric.lowerTitle) additions recorded in this snapshot."
    }

    static func growthAccessibilityLabel(
        metric: LibraryGrowthMetric,
        range: LibraryGrowthRange,
        point: LibraryGrowthPoint
    ) -> String {
        let period = range == .year ? point.key : monthLabel(point.key)
        let unit: String
        switch metric {
        case .tracks: unit = "track"
        case .albums: unit = "album"
        case .artists: unit = "artist"
        case .playlists: unit = "playlist"
        case .favorites: unit = "favorite"
        }
        let plural = point.count == 1 ? unit : unit + "s"
        let verb = metric == .favorites ? "modified" : "added"
        return "\(formatInteger(point.count)) \(plural) \(verb) in \(period)"
    }

    static func growthFootnote(for insights: LibraryInsights) -> String {
        func span(earliest: String?, latest: String?) -> String? {
            let parts = [
                earliest.map { "earliest \(formatDate($0))" },
                latest.map { "latest \(formatDate($0))" }
            ].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        var lines: [String] = []
        if let tracks = span(earliest: insights.additions.earliestTrackAdded, latest: insights.additions.latestTrackAdded) {
            lines.append("Track additions — \(tracks)")
        }
        if let albums = span(earliest: insights.additions.earliestAlbumAdded, latest: insights.additions.latestAlbumAdded) {
            lines.append("Album additions — \(albums)")
        }
        return lines.isEmpty ? "No addition dates reported in this snapshot." : lines.joined(separator: "\n")
    }

    static func byTypeSummary(_ items: [LibraryTypeCount]) -> String {
        let sorted = sortedTypes(items)
        guard !sorted.isEmpty else { return "No type breakdown reported." }
        return sorted.map { "\(typeLabel($0.type)) \(formatInteger($0.count))" }.joined(separator: " · ")
    }

    static func playlistSummary(_ playlists: LibraryPlaylists) -> String {
        let average = String(format: "%.1f", playlists.averageItems.isFinite ? max(0, playlists.averageItems) : 0)
        return [
            formatCount(playlists.total, singular: "playlist"),
            "\(formatInteger(playlists.withItems)) with items",
            formatCount(playlists.totalItems, singular: "item"),
            "\(average) average items"
        ].joined(separator: " · ")
    }

    static func playlistLargestMeta(_ playlist: LibraryPlaylistHighlight) -> String {
        let added = "Added \(formatOptionalDate(playlist.addedDate))"
        let played = playlist.lastPlayedDate.map { "Last played \(formatDate($0))" } ?? "Not recorded as played"
        return "\(formatCount(playlist.trackCount, singular: "track")) · \(added) · \(played)"
    }

    static func playlistRecentMeta(_ playlist: LibraryRecentPlaylist) -> String {
        "\(formatCount(playlist.trackCount, singular: "track")) · Added \(formatDate(playlist.addedDate))"
    }

    static func playlistBadges(_ playlist: LibraryPlaylistHighlight) -> [String] {
        var badges: [String] = []
        if playlist.isFavorite { badges.append("Favorite") }
        if playlist.isShared { badges.append("Shared") }
        return badges
    }

    static func activitySummary(_ activity: LibraryActivity) -> String {
        let first = activity.firstDate.map { formatDate($0) }
        let last = activity.lastDate.map { formatDate($0) }
        switch (first, last) {
        case let (first?, last?): return "First recorded change \(first) · Latest \(last)"
        case let (first?, nil): return "First recorded change \(first)"
        case let (nil, last?): return "Latest recorded change \(last)"
        default: return "Change date range not reported."
        }
    }

    static func activityDetail(_ year: LibraryActivityYear) -> String {
        [
            "+\(formatInteger(year.addedTracks)) tracks",
            "−\(formatInteger(year.removedTracks)) tracks",
            "+\(formatInteger(year.addedPlaylists)) playlists",
            "−\(formatInteger(year.removedPlaylists)) playlists"
        ].joined(separator: " · ")
    }

    static func transactionTypeLabel(_ item: LibraryTypeCount) -> String {
        "\(typeLabel(item.type)): \(formatInteger(item.count))"
    }

    static func sortedActivityMonths(_ items: [LibraryActivityMonth]) -> [LibraryActivityMonth] {
        items.sorted { lhs, rhs in
            if lhs.month != rhs.month { return lhs.month < rhs.month }
            return lhs.activityEvents < rhs.activityEvents
        }
    }

    static func activityChartPoints(
        for insights: LibraryInsights,
        range: LibraryGrowthRange
    ) -> [LibraryActivityChartPoint] {
        switch range {
        case .year:
            return sortedActivity(insights.activity.byYear).map {
                LibraryActivityChartPoint(
                    key: $0.year, label: $0.year, activityEvents: $0.activityEvents,
                    addedTracks: $0.addedTracks, removedTracks: $0.removedTracks,
                    addedPlaylists: $0.addedPlaylists, removedPlaylists: $0.removedPlaylists
                )
            }
        case .month:
            return sortedActivityMonths(insights.activity.byMonth).map {
                LibraryActivityChartPoint(
                    key: $0.month, label: monthLabel($0.month), activityEvents: $0.activityEvents,
                    addedTracks: $0.addedTracks, removedTracks: $0.removedTracks,
                    addedPlaylists: $0.addedPlaylists, removedPlaylists: $0.removedPlaylists
                )
            }
        }
    }

    static func activityChartEmptyMessage(range: LibraryGrowthRange) -> String {
        switch range {
        case .year: return "No dated yearly activity to chart in this snapshot."
        case .month: return "No dated monthly activity to chart in this snapshot."
        }
    }

    static func activityChartAccessibilityLabel(_ point: LibraryActivityChartPoint) -> String {
        var parts = [
            "Added tracks \(formatInteger(point.addedTracks))",
            "removed tracks \(formatInteger(point.removedTracks))",
            "added playlists \(formatInteger(point.addedPlaylists))",
            "removed playlists \(formatInteger(point.removedPlaylists))"
        ]
        parts.append("across \(formatInteger(point.activityEvents)) \(point.activityEvents == 1 ? "change" : "changes")")
        return "\(point.label): " + parts.joined(separator: ", ")
    }

    static func sourceSummary(throughDate: String?) -> String {
        let through = throughDate.map { formatDate($0) } ?? "unknown date"
        return FormatSupport.sourceSummary(
            files: FeatureDatabaseLocation.fileName,
            besideDashboard: false,
            through: through
        )
    }
}
