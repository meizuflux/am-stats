/// Top-level sections in the sidebar.
/// Raw IDs 0..10 are preserved so existing saved sessions remain valid.
enum HistorySection: Int, CaseIterable, Sendable {
    case overview = 0
    case years = 1
    case library = 7
    case songs = 8
    case artists = 9
    case albums = 10

    struct SidebarGroup: Equatable, Sendable {
        let title: String?
        let sections: [HistorySection]
    }

    static let sidebarGroups: [SidebarGroup] = [
        SidebarGroup(title: "History", sections: [.overview, .years]),
        SidebarGroup(title: "Library", sections: [.songs, .artists, .albums, .library])
    ]

    static let sidebarOrder: [HistorySection] = sidebarGroups.flatMap(\.sections)

    static let allCases: [HistorySection] = [
        .overview, .years, .songs, .artists, .albums, .library
    ]

    var isDashboard: Bool { self == .overview || self == .years }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .years: return "Calendar"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .songs: return "Songs"
        case .library: return "Playlists"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .years: return "calendar"
        case .artists: return "music.mic"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        case .library: return "music.note.list"
        }
    }

    var toolTipText: String {
        switch self {
        case .overview: return "Summary of recorded listening time"
        case .years: return "Browse listening history by year, month and day"
        case .artists: return "Browse every credited artist across all recorded history"
        case .albums: return "Browse observed albums by title and credited artist"
        case .songs: return "Search every song and inspect monthly plays, skips and listening patterns"
        case .library: return "Playlists, saved library additions, favorites and listening overlap"
        }
    }
}
