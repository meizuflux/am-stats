import Foundation

// MARK: - Detail route identity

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

    /// An album credit as observed in day detail: the credited artist is known,
    /// even when it is missing (`nil`).
    static func creditedAlbum(title: String?, artist: String?) -> MusicRoute? {
        guard let display = MusicIdentity.display(title) else { return nil }
        return .album(title: display, artist: MusicIdentity.display(artist), artistIsKnown: true)
    }

    /// An album reference that only carries a title (Replay rankings, etc.).
    /// Resolution offers a candidate picker when several credited artists have
    /// an observed album with this title.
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

// MARK: - Navigation origin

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
        focusID: String? = nil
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
    }
}

// MARK: - Navigation stack

/// Back stack for artist → album → song detail browsing. Opening from a source
/// records the origin once. In-flow links push; Back pops to the previous detail
/// page, and Back from the first page returns the untouched origin state.
final class MusicNavigationModel {
    enum BackResult: Equatable, Sendable {
        case route(MusicRoute)
        case origin(MusicOriginState?)
        case none
    }

    private(set) var stack: [MusicRoute] = []
    private(set) var origin: MusicOriginState?

    var current: MusicRoute? { stack.last }
    var canGoBack: Bool { !stack.isEmpty }
    var depth: Int { stack.count }

    /// Opens a detail page from a source view. Any previous detail stack is
    /// replaced so the new origin is the one restored on Back.
    func open(_ route: MusicRoute, from origin: MusicOriginState? = nil) {
        self.origin = origin
        stack = [route]
    }

    /// Pushes an in-flow detail link. Repeating the current route is a no-op.
    @discardableResult
    func push(_ route: MusicRoute) -> Bool {
        guard stack.last != route else { return false }
        stack.append(route)
        return true
    }

    /// Replaces the current page, used when an ambiguous route's candidate
    /// picker resolves to an exact entity without stacking the picker twice.
    @discardableResult
    func replaceTop(with route: MusicRoute) -> Bool {
        guard stack.last != route else { return false }
        if stack.isEmpty {
            stack = [route]
        } else {
            stack[stack.count - 1] = route
        }
        return true
    }

    /// Pops one detail page, or closes the flow and returns the recorded origin.
    @discardableResult
    func back() -> BackResult {
        if stack.count > 1 {
            stack.removeLast()
            return .route(stack[stack.count - 1])
        }
        if stack.count == 1 {
            stack.removeAll()
            let restored = origin
            origin = nil
            return .origin(restored)
        }
        return .none
    }

    /// Closes the entire detail flow and hands back the origin state.
    @discardableResult
    func close() -> MusicOriginState? {
        let restored = origin
        stack.removeAll()
        origin = nil
        return restored
    }
}
