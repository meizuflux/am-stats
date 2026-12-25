import Foundation

/// Monthly rankings are truncated in the archive. A missing artist is unknown,
/// never an inferred zero. The same display key is used by the Replay exporter.
struct ReplayArtistTimeline {
    struct Point: Equatable {
        let name: String
        let rank: Int
        let share: Double
        let milliseconds: Int64
    }

    struct Month {
        let key: String
        let partial: Bool
        let artists: [Point]
        let topSong: String?
    }

    struct Link {
        let startMonth: Int
        let start: Point
        let end: Point
    }

    let months: [Month?]
    let links: [Link]
    let colorIndices: [String: Int]

    init?(year: String, periods: [ReplayPeriod]) {
        guard year.count == 4, Int(year) != nil else { return nil }
        var slots = [Month?](repeating: nil, count: 12)
        var colors: [String: Int] = [:]
        var segments: [Link] = []
        for period in periods where period.key.hasPrefix(year + "-") && period.milliseconds > 0 {
            guard let month = ReplayStoryFormat.parseKey(period.key)?.month else { continue }
            let ranks = ReplayStoryBuilder.sortedRanks(period.artists)
                .filter { $0.milliseconds > 0 && $0.milliseconds <= period.milliseconds }
                .prefix(5)
            let points = ranks.enumerated().map { offset, artist in
                Point(name: artist.name, rank: offset + 1,
                      share: Double(artist.milliseconds) / Double(period.milliseconds),
                      milliseconds: artist.milliseconds)
            }
            guard !points.isEmpty else { continue }
            slots[month - 1] = Month(key: period.key, partial: period.partial, artists: points,
                                     topSong: ReplayStoryBuilder.sortedRanks(period.songs)
                                        .first(where: { $0.milliseconds > 0 })?.name)
        }
        guard slots.compactMap({ $0 }).count >= 2 else { return nil }
        for (index, slot) in slots.enumerated() {
            guard let slot else { continue }
            for point in slot.artists {
                if colors[point.name] == nil { colors[point.name] = colors.count }
                guard index > 0, let prior = slots[index - 1]?.artists.first(where: { $0.name == point.name }) else { continue }
                segments.append(Link(startMonth: index - 1, start: prior, end: point))
            }
        }
        months = slots
        links = segments
        colorIndices = colors
    }
}
