import Foundation

// MARK: - Identity normalization

/// Shared display/identity helpers for detail pages. Identity matching folds
/// case, diacritics and width and collapses whitespace, but display strings are
/// preserved exactly as recorded (trimmed). Missing labels never become links.
enum MusicIdentity {
    static func display(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = FormatSupport.fold(trimmed.precomposedStringWithCanonicalMapping)
        let collapsed = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }
}

// MARK: - Source and coverage models

enum MusicSourceStatus: Equatable, Sendable {
    case available
    case missing
    case invalid

    var isAvailable: Bool { self == .available }

    var coverageWord: String {
        switch self {
        case .available: return "available"
        case .missing: return "missing"
        case .invalid: return "invalid"
        }
    }

    func description(for source: String) -> String {
        switch self {
        case .available:
            return "\(source) is available."
        case .missing:
            return "\(source) is missing from listening.duckdb."
        case .invalid:
            return "\(source) in listening.duckdb could not be read as schema version 1."
        }
    }
}

enum MusicCoverageState: String, Equatable, Sendable {
    case complete
    case partial
    case unavailable
}

/// Optional day-detail counters are honest: a missing counter is unknown, never
/// zero. `value` is the sum over matched rows only, and `state` says whether
/// every contributing row was covered.
struct MusicCounterCoverage: Equatable, Sendable {
    let value: Int?
    let matchedRows: Int
    let totalRows: Int

    var state: MusicCoverageState {
        guard totalRows > 0, matchedRows > 0 else { return .unavailable }
        return matchedRows == totalRows ? .complete : .partial
    }

    var isComplete: Bool { state == .complete }
}

enum MusicMissingReason: Equatable, Sendable {
    case notFound
    case sourcesUnavailable
    case invalidReference
    case ambiguous
}

// MARK: - Detail scope

/// Active time window for the detail inspector sidebar.
/// Keeps monthly song counts honest (never slicing monthly buckets into rolling days).
struct MusicDetailScope: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case allTime
        case year(Int)
        case month(Int, Int) // year, 1-12
        case dayRange(startISO: String, endISO: String)
    }

    let kind: Kind
    let label: String

    static let allTime = MusicDetailScope(kind: .allTime, label: "All Time")

    var isAllTime: Bool { kind == .allTime }

    /// Exact `YYYY-MM` / `YYYY-` prefix for monthly `SongRecord` buckets; `nil` for rolling day windows.
    var supportsMonthlySongCounts: Bool {
        switch kind {
        case .allTime, .year, .month: return true
        case .dayRange: return false
        }
    }

    func includesMonth(_ monthKey: String) -> Bool {
        switch kind {
        case .allTime: return true
        case .year(let y): return monthKey.hasPrefix(String(format: "%04d-", y))
        case .month(let y, let m): return monthKey == String(format: "%04d-%02d", y, m)
        case .dayRange: return false
        }
    }

    func includesDate(_ iso: String) -> Bool {
        switch kind {
        case .allTime: return true
        case .year(let y): return iso.hasPrefix(String(format: "%04d-", y))
        case .month(let y, let m): return iso.hasPrefix(String(format: "%04d-%02d", y, m))
        case .dayRange(let startISO, let endISO): return iso >= startISO && iso <= endISO
        }
    }

    func dayNumberRange(clampedTo store: DashboardStore) -> ClosedRange<Int>? {
        let startDay: Int
        let endDay: Int
        switch kind {
        case .allTime:
            startDay = store.allTimeStartDayNumber
            endDay = store.endDayNumber
        case .year(let y):
            startDay = CivilDate(year: y, month: 1, day: 1).dayNumber
            endDay = CivilDate(year: y, month: 12, day: 31).dayNumber
        case .month(let y, let m):
            startDay = CivilDate(year: y, month: m, day: 1).dayNumber
            let nextYear = m == 12 ? y + 1 : y
            let nextMonth = m == 12 ? 1 : m + 1
            endDay = CivilDate(year: nextYear, month: nextMonth, day: 1).dayNumber - 1
        case .dayRange(let startISO, let endISO):
            guard let s = CivilDate.parseISO(startISO), let e = CivilDate.parseISO(endISO) else { return nil }
            startDay = s.dayNumber
            endDay = e.dayNumber
        }
        let lo = max(store.allTimeStartDayNumber, startDay)
        let hi = min(store.endDayNumber, endDay)
        guard lo <= hi else { return nil }
        return lo...hi
    }
}

// MARK: - Page models

struct MusicGenreCredit: Equatable, Sendable {
    let name: String
    let milliseconds: Int64
    let share: Double
}

struct MusicArtistPlayActivity: Equatable, Sendable {
    let creditedMilliseconds: Int64
    let activeDayCount: Int
    let firstDayISO: String?
    let lastDayISO: String?
    let topGenres: [MusicGenreCredit]
    let hasUnknownGenreTime: Bool
}

struct MusicSongLink: Equatable, Sendable {
    let id: String
    let title: String
    let artist: String?
    let totalPlays: Int
    let totalSkips: Int
    let totalMilliseconds: Int64
    let route: MusicRoute
}

struct MusicAlbumLink: Equatable, Sendable {
    let title: String
    let artist: String?
    let observedMilliseconds: Int64
    let observedDayCount: Int
    let trackCount: Int
    let route: MusicRoute
    let representativeSongID: String?
    let representativeSongTitle: String?

    init(
        title: String,
        artist: String?,
        observedMilliseconds: Int64,
        observedDayCount: Int,
        trackCount: Int,
        route: MusicRoute,
        representativeSongID: String? = nil,
        representativeSongTitle: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.observedMilliseconds = observedMilliseconds
        self.observedDayCount = observedDayCount
        self.trackCount = trackCount
        self.route = route
        self.representativeSongID = representativeSongID
        self.representativeSongTitle = representativeSongTitle
    }
}

enum MusicTrackSongResolution: Equatable, Sendable {
    case resolved(id: String, title: String, artist: String?, route: MusicRoute)
    case ambiguous(route: MusicRoute, candidateCount: Int)
    case notInSongs
    case songsUnavailable(MusicSourceStatus)
}

struct MusicAlbumTrack: Equatable, Sendable {
    let title: String
    let observedMilliseconds: Int64
    let observedDayCount: Int
    let firstObservedDate: String
    let lastObservedDate: String
    let plays: MusicCounterCoverage
    let skips: MusicCounterCoverage
    let songResolution: MusicTrackSongResolution
}

struct MusicArtistPage: Equatable, Sendable {
    let name: String
    let route: MusicRoute
    let playActivity: MusicArtistPlayActivity?
    let songs: [MusicSongLink]
    let albums: [MusicAlbumLink]
    let dashboardStatus: MusicSourceStatus
    let songsStatus: MusicSourceStatus
    let daysStatus: MusicSourceStatus
    let notes: [String]
}

struct MusicAlbumPage: Equatable, Sendable {
    let title: String
    let artist: String?
    let artistRoute: MusicRoute?
    let observedMilliseconds: Int64
    let observedDayCount: Int
    let firstObservedDate: String
    let lastObservedDate: String
    let rowCount: Int
    let untitledRowCount: Int
    let untitledMilliseconds: Int64
    let plays: MusicCounterCoverage
    let skips: MusicCounterCoverage
    let tracks: [MusicAlbumTrack]
    let route: MusicRoute
    let songsStatus: MusicSourceStatus
    let daysStatus: MusicSourceStatus
    let notes: [String]
}

struct MusicObservedSong: Equatable, Sendable {
    let observedMilliseconds: Int64
    let observedDayCount: Int
    let firstObservationDate: String?
    let lastObservationDate: String?
    let observationDates: [String]
    let dailyTime: [String: Int64]
    let plays: MusicCounterCoverage
    let skips: MusicCounterCoverage
    let albums: [MusicAlbumLink]
    let rowsWithMissingAlbum: Int
    let missingAlbumMilliseconds: Int64
}

struct MusicSongPage: Equatable, Sendable {
    let title: String
    let artist: String?
    let artistRoute: MusicRoute?
    let record: SongRecord?
    let route: MusicRoute
    let songsStatus: MusicSourceStatus
    let daysStatus: MusicSourceStatus
    let observed: MusicObservedSong?
    let notes: [String]

    var isPartial: Bool { record == nil }
}

struct MusicSongCandidate: Equatable, Sendable {
    let id: String
    let title: String
    let artist: String?
    let albumTitle: String?
    let durationMS: Int64?
    let catalogID: String?
    let memberIDs: [String]
    let totalPlays: Int
    let totalSkips: Int
    let totalMilliseconds: Int64

    init(
        id: String,
        title: String,
        artist: String?,
        albumTitle: String? = nil,
        durationMS: Int64? = nil,
        catalogID: String? = nil,
        memberIDs: [String] = [],
        totalPlays: Int,
        totalSkips: Int,
        totalMilliseconds: Int64
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.albumTitle = albumTitle
        self.durationMS = durationMS
        self.catalogID = catalogID
        self.memberIDs = memberIDs
        self.totalPlays = totalPlays
        self.totalSkips = totalSkips
        self.totalMilliseconds = totalMilliseconds
    }

    var route: MusicRoute {
        .song(id: id, title: title, artist: artist)
    }

    /// Only metadata-backed album text is shown; never inferred from a title.
    var displayAlbumTitle: String? {
        MusicIdentity.display(albumTitle)
    }

    /// Media length only, distinct from accumulated listening time.
    var displayDurationMS: Int64? {
        guard let durationMS, durationMS > 0 else { return nil }
        return durationMS
    }

    /// Verified Apple Music catalog ID used for local artwork lookup only.
    var displayCatalogID: String? {
        MusicIdentity.display(catalogID)
    }

    /// Visible chooser differentiation: album, media length, existing counters,
    /// and always a visible track ID fallback so independent rows stay distinguishable.
    var chooserMetadataText: String {
        var parts: [String] = []
        if let album = displayAlbumTitle {
            parts.append(album)
        }
        if let length = displayDurationMS {
            parts.append("Length \(FormatSupport.formatDuration(milliseconds: length))")
        }
        parts.append("\(totalPlays) \(totalPlays == 1 ? "play" : "plays")")
        parts.append("\(totalSkips) \(totalSkips == 1 ? "skip" : "skips")")
        parts.append(FormatSupport.formatDuration(milliseconds: totalMilliseconds))
        parts.append("Track ID \(id)")
        return parts.joined(separator: " · ")
    }

    var chooserAccessibilityLabel: String {
        var details = "\(title) by \(artist ?? "artist not listed")"
        if let album = displayAlbumTitle {
            details += ", album \(album)"
        }
        if let length = displayDurationMS {
            details += ", length \(FormatSupport.formatDuration(milliseconds: length))"
        }
        details += ", \(totalPlays) \(totalPlays == 1 ? "play" : "plays"), track ID \(id)"
        return "Choose song \(details)"
    }
}

struct MusicAlbumCandidate: Equatable, Sendable {
    let title: String
    let artist: String?
    let observedMilliseconds: Int64
    let observedDayCount: Int
    let trackCount: Int

    var route: MusicRoute {
        .album(title: title, artist: artist, artistIsKnown: true)
    }
}

struct MusicUnavailablePage: Equatable, Sendable {
    let kind: MusicDetailKind
    let query: String?
    let reason: MusicMissingReason
    let title: String
    let message: String
    let notes: [String]
}

enum MusicDetailPage: Equatable, Sendable {
    case artist(MusicArtistPage)
    case album(MusicAlbumPage)
    case song(MusicSongPage)
    case songChoices(title: String, artist: String?, candidates: [MusicSongCandidate])
    case albumChoices(title: String, candidates: [MusicAlbumCandidate])
    case unavailable(MusicUnavailablePage)

    var kind: MusicDetailKind {
        switch self {
        case .artist: return .artist
        case .album, .albumChoices: return .album
        case .song, .songChoices: return .song
        case .unavailable(let page): return page.kind
        }
    }
}
