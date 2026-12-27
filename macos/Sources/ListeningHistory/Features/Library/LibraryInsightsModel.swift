import Foundation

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
            files: ListeningDatabaseLocation.fileName,
            besideDashboard: false,
            through: through
        )
    }
}
