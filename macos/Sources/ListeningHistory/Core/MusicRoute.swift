import Foundation


/// A destination in the shared all-history detail browser.
///
/// Under v2, routes carry typed snapshot-local IDs (`artistID`, `albumID`,
/// `recordingID`, `trackID`). String fields remain for display labels and
/// optional Replay links that lack snapshot-local integer IDs.
enum MusicRoute: Hashable, Sendable {
    case artist(id: Int64?, name: String)
    case album(id: Int64?, title: String, artist: String?, artistIsKnown: Bool)
    case song(recordingID: Int64?, trackID: Int64?, id: String?, title: String?, artist: String?)

    static func artistLink(_ name: String?, id: Int64? = nil) -> MusicRoute? {
        guard let display = MusicIdentity.display(name) else { return nil }
        return .artist(id: id, name: display)
    }

    static func creditedAlbum(title: String?, artist: String?, id: Int64? = nil) -> MusicRoute? {
        guard let display = MusicIdentity.display(title) else { return nil }
        return .album(id: id, title: display, artist: MusicIdentity.display(artist), artistIsKnown: true)
    }

    static func titleOnlyAlbum(_ title: String?) -> MusicRoute? {
        guard let display = MusicIdentity.display(title) else { return nil }
        return .album(id: nil, title: display, artist: nil, artistIsKnown: false)
    }

    static func songLink(
        id: String?,
        title: String?,
        artist: String?,
        recordingID: Int64? = nil,
        trackID: Int64? = nil
    ) -> MusicRoute? {
        let trimmedID = MusicIdentity.display(id)
        let trimmedTitle = MusicIdentity.display(title)
        guard recordingID != nil || trackID != nil || trimmedID != nil || trimmedTitle != nil else { return nil }
        return .song(
            recordingID: recordingID,
            trackID: trackID,
            id: trimmedID,
            title: trimmedTitle,
            artist: MusicIdentity.display(artist)
        )
    }

    static func songLink(_ record: SongRecord) -> MusicRoute {
        let parsed = Self.parseCanonicalSongKey(record.id)
        return .song(
            recordingID: parsed.recordingID,
            trackID: parsed.trackID,
            id: record.id,
            title: record.title,
            artist: record.displayArtist
        )
    }

    static func parseCanonicalSongKey(_ raw: String?) -> (recordingID: Int64?, trackID: Int64?) {
        guard let raw else { return (nil, nil) }
        if raw.hasPrefix("recording:"), let value = Int64(raw.dropFirst("recording:".count)) {
            return (value, nil)
        }
        if raw.hasPrefix("track:"), let value = Int64(raw.dropFirst("track:".count)) {
            return (nil, value)
        }
        return (nil, nil)
    }

    var artistID: Int64? {
        if case let .artist(id, _) = self { return id }
        return nil
    }

    var albumID: Int64? {
        if case let .album(id, _, _, _) = self { return id }
        return nil
    }

    var recordingID: Int64? {
        if case let .song(recordingID, _, _, _, _) = self { return recordingID }
        return nil
    }

    var trackID: Int64? {
        if case let .song(_, trackID, _, _, _) = self { return trackID }
        return nil
    }

    static func songKey(recordingID: Int64?, standaloneTrackID: Int64?) -> String? {
        if let recordingID { return "recording:\(recordingID)" }
        if let standaloneTrackID { return "track:\(standaloneTrackID)" }
        return nil
    }

    var canonicalSongKey: String? {
        guard case let .song(recordingID, trackID, id, _, _) = self else { return nil }
        if let key = Self.songKey(recordingID: recordingID, standaloneTrackID: trackID) {
            return key
        }
        let parsed = Self.parseCanonicalSongKey(id)
        return Self.songKey(recordingID: parsed.recordingID, standaloneTrackID: parsed.trackID)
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
