import Foundation

enum SongsPresentation {
    static func fold(_ value: String) -> String {
        FormatSupport.fold(value)
    }

    static func tokens(for query: String) -> [String] {
        SongExplorerIndex.tokens(for: query)
    }

    static func sort(_ songs: [SongRecord], by sort: SongSort) -> [SongRecord] {
        switch sort {
        case .plays:
            return songs.sorted { lhs, rhs in
                if lhs.hasUnknownPlayCounts != rhs.hasUnknownPlayCounts { return !lhs.hasUnknownPlayCounts }
                if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
                return SongRecord.titleOrder(lhs, rhs)
            }
        case .time:
            return songs.sorted { lhs, rhs in
                if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
                if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                return SongRecord.titleOrder(lhs, rhs)
            }
        case .skips:
            return songs.sorted { lhs, rhs in
                if lhs.hasUnknownPlayCounts != rhs.hasUnknownPlayCounts { return !lhs.hasUnknownPlayCounts }
                if lhs.totalSkips != rhs.totalSkips { return lhs.totalSkips > rhs.totalSkips }
                if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
                if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
                return SongRecord.titleOrder(lhs, rhs)
            }
        }
    }

    static func monthTitle(_ month: String) -> String {
        let parts = month.split(separator: "-")
        if parts.count == 2, let year = Int(parts[0]), let index = Int(parts[1]), (1...12).contains(index) {
            return "\(CivilDate.monthNames[index - 1]) \(year)"
        }
        return month
    }

    static func sourceSummary(sourcePath: String?, through: String?, songCount: Int) -> String {
        let throughText = through.map { CivilDate.parseISO($0)?.monthDayYear ?? $0 } ?? "Activity only"
        let label = "\(songCount) \(songCount == 1 ? "song" : "songs")"
        let usesDatabase = ListeningDatabaseLocation.url(beside: sourcePath) != nil
            || SongsArchive.isDirectDatabasePath(sourcePath)
        return FormatSupport.sourceSummary(
            files: usesDatabase ? ListeningDatabaseLocation.fileName : SongsArchive.fileName,
            through: throughText,
            details: [label]
        )
    }
}
