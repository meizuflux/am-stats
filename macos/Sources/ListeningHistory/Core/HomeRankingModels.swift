import Foundation

enum HomeRankingKind: Sendable { case songs, artists }

struct HomeRankItem: Sendable, Equatable {
    let rank: Int
    let title: String
    let subtitle: String?
    let value: String
    let route: MusicRoute
    let song: SongRecord?
    let shareRatio: Double

    init(
        rank: Int,
        title: String,
        subtitle: String?,
        value: String,
        route: MusicRoute,
        song: SongRecord?,
        shareRatio: Double = 0
    ) {
        self.rank = rank
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.route = route
        self.song = song
        self.shareRatio = shareRatio
    }
}

/// Song counts come from Daily Tracks. Monthly buckets cannot answer rolling-day queries.
enum HomeSongScope: Hashable, Sendable {
    case all
    case year(Int)
    case month(Int, Int)

    var prefix: String {
        switch self {
        case .all: return ""
        case .year(let year): return String(year)
        case .month(let year, let month): return String(format: "%04d-%02d", year, month)
        }
    }

    func ranked(_ archive: SongsArchive) -> [HomeRankItem] {
        let key = prefix
        var rows: [(record: SongRecord, count: Int)] = []
        for song in archive.songs {
            if Task.isCancelled { return [] }
            let count = key.isEmpty ? song.totalPlays : song.months.reduce(0) {
                $0 + ($1.month.hasPrefix(key) ? $1.plays : 0)
            }
            if count > 0 { rows.append((song, count)) }
        }
        rows.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.record.title != $1.record.title { return $0.record.title < $1.record.title }
            return $0.record.id < $1.record.id
        }
        let topCount = max(1, rows.first?.count ?? 1)
        return rows.prefix(100).enumerated().map { index, row in
            let (song, count) = row
            return HomeRankItem(
                rank: index + 1,
                title: song.title,
                subtitle: song.artist,
                value: "\(FormatSupport.groupedInteger(count)) \(count == 1 ? "play" : "plays")",
                route: .song(id: song.id, title: song.title, artist: song.artist),
                song: song,
                shareRatio: Double(count) / Double(topCount)
            )
        }
    }
}
