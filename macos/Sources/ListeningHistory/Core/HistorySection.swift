/// Top-level sections in the sidebar and legacy saved-route compatibility.
/// Raw IDs 0..10 are preserved so existing saved sessions remain valid.
enum HistorySection: Int, CaseIterable, Sendable {
    case overview = 0
    case years = 1
    case eras = 2
    case insights = 3
    case replay = 4
    case statistics = 5
    case discovery = 6
    case library = 7
    case songs = 8
    case artists = 9
    case albums = 10

    struct SidebarGroup: Equatable, Sendable {
        let title: String?
        let sections: [HistorySection]
    }

    /// Single ordered destination list shared by the sidebar and Go menu.
    static let sidebarGroups: [SidebarGroup] = [
        SidebarGroup(title: "History", sections: [.overview, .years, .eras]),
        SidebarGroup(title: "Library", sections: [.songs, .artists, .albums, .library]),
        SidebarGroup(title: "Explore", sections: [.discovery, .insights, .replay])
    ]

    static let sidebarOrder: [HistorySection] = sidebarGroups.flatMap(\.sections)

    static let allCases: [HistorySection] = [
        .overview, .years, .eras, .insights, .replay, .statistics, .songs, .discovery, .library, .artists, .albums
    ]

    /// Routes not shown directly in the sidebar highlight their parent destination.
    var sidebarParent: HistorySection {
        switch self {
        case .statistics: return .insights
        default: return self
        }
    }

    /// Unavailable destinations kept visible as dimmed WIP entries for now
    /// while their views are still in development.
    var isWorkInProgress: Bool {
        switch self {
        case .eras, .discovery, .insights, .replay, .statistics: return true
        case .overview, .years, .songs, .artists, .albums, .library: return false
        }
    }

    var isDashboard: Bool { self == .overview || self == .years }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .years: return "Calendar"
        case .eras: return "Timeline"
        case .insights: return "Insights"
        case .replay: return "Replay"
        case .statistics: return "Statistics"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .songs: return "Songs"
        case .discovery: return "Discovery"
        case .library: return "Playlists"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .years: return "calendar"
        case .eras: return "clock.arrow.circlepath"
        case .insights: return "sparkles"
        case .replay: return "play.circle"
        case .statistics: return "chart.bar"
        case .artists: return "music.mic"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        case .discovery: return "sparkle.magnifyingglass"
        case .library: return "music.note.list"
        }
    }

    var toolTipText: String {
        switch self {
        case .overview: return "Summary of recorded listening time"
        case .years: return "Browse listening history by year, month and day"
        case .eras: return "Explore detected listening eras on a timeline"
        case .insights: return "Explore listening patterns, eras and statistics"
        case .replay: return "Step through listening history as a visual story"
        case .statistics: return "Historical plays, skips and ranked artists and songs"
        case .artists: return "Browse every credited artist across all recorded history"
        case .albums: return "Browse observed albums by title and credited artist"
        case .songs: return "Search every song and inspect monthly plays, skips and listening patterns"
        case .discovery: return "Find similar songs from session co-listening history"
        case .library: return "Playlists, saved library additions, favorites and listening overlap"
        }
    }
}
