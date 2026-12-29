import Foundation


/// A destination in the shared all-history detail browser.
///
/// Album and song rows in the sibling handoffs do not always carry a stable ID,
/// so a route keeps the identity evidence that is actually available. An album
/// route with `artistIsKnown == false` is a title-only reference (for example a
/// Replay ranking) and must not be silently merged with a different credited
/// artist's album of the same name. A song route always resolves its exact ID
/// first, then a unique title+artist pair, then a unique title when the artist
/// is absent.
enum MusicRoute: Hashable, Sendable {
    case artist(name: String)
    case album(title: String, artist: String?, artistIsKnown: Bool)
    case song(id: String?, title: String?, artist: String?)

    static func artistLink(_ name: String?) -> MusicRoute? {
        guard let display = MusicIdentity.display(name) else { return nil }
        return .artist(name: display)
    }

    static func creditedAlbum(title: String?, artist: String?) -> MusicRoute? {
        guard let display = MusicIdentity.display(title) else { return nil }
        return .album(title: display, artist: MusicIdentity.display(artist), artistIsKnown: true)
    }

    static func titleOnlyAlbum(_ title: String?) -> MusicRoute? {
        guard let display = MusicIdentity.display(title) else { return nil }
        return .album(title: display, artist: nil, artistIsKnown: false)
    }

    static func songLink(id: String?, title: String?, artist: String?) -> MusicRoute? {
        let trimmedID = MusicIdentity.display(id)
        let trimmedTitle = MusicIdentity.display(title)
        guard trimmedID != nil || trimmedTitle != nil else { return nil }
        return .song(id: trimmedID, title: trimmedTitle, artist: MusicIdentity.display(artist))
    }

    static func songLink(_ record: SongRecord) -> MusicRoute {
        .song(id: record.id, title: record.title, artist: record.displayArtist)
    }

    var kind: MusicDetailKind {
        switch self {
        case .artist: return .artist
        case .album: return .album
        case .song: return .song
        }
    }
}

enum MusicDetailKind: String, Equatable, Sendable {
    case artist
    case album
    case song

    var title: String {
        switch self {
        case .artist: return "Artist"
        case .album: return "Album"
        case .song: return "Song"
        }
    }
}


/// State captured from the source view when a detail page opens. The detail
/// flow shows all recorded history; returning restores the source's active
/// range, artist filter, selection, search, scroll offset and focus instead of
/// mutating them while the user browses details.
struct MusicOriginState: Equatable, Sendable {
    var section: HistorySection?
    var timeRange: TimeRange?
    var customDayCount: Int?
    var artistFilter: String?
    var selectedDayISO: String?
    var selectionID: String?
    var searchQuery: String?
    var sortRawValue: Int?
    var scrollX: Double?
    var scrollY: Double?
    var focusID: String?
    var scopedFilter: HomeSelection?
    var expandedRanking: HomeRankingKind?
    var expandedRankingQuery: String?

    init(
        section: HistorySection? = nil,
        timeRange: TimeRange? = nil,
        customDayCount: Int? = nil,
        artistFilter: String? = nil,
        selectedDayISO: String? = nil,
        selectionID: String? = nil,
        searchQuery: String? = nil,
        sortRawValue: Int? = nil,
        scrollX: Double? = nil,
        scrollY: Double? = nil,
        focusID: String? = nil,
        scopedFilter: HomeSelection? = nil,
        expandedRanking: HomeRankingKind? = nil,
        expandedRankingQuery: String? = nil
    ) {
        self.section = section
        self.timeRange = timeRange
        self.customDayCount = customDayCount
        self.artistFilter = artistFilter
        self.selectedDayISO = selectedDayISO
        self.selectionID = selectionID
        self.searchQuery = searchQuery
        self.sortRawValue = sortRawValue
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.focusID = focusID
        self.scopedFilter = scopedFilter
        self.expandedRanking = expandedRanking
        self.expandedRankingQuery = expandedRankingQuery
    }
}

struct MusicDetailLocation {
    let stack: [MusicRoute]
    let origin: MusicOriginState?
    let forward: [(route: MusicRoute, origin: MusicOriginState?)]
}
