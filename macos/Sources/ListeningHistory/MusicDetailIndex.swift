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
        let folded = trimmed
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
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

    func description(for file: String) -> String {
        switch self {
        case .available:
            return "\(file) is available."
        case .missing:
            return "\(file) is missing beside dashboard.json."
        case .invalid:
            return "\(file) could not be read as a valid schema version 1 file."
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
    let plays: MusicCounterCoverage
    let skips: MusicCounterCoverage
    let albums: [MusicAlbumLink]
    let rowsWithMissingAlbum: Int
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
    let totalPlays: Int
    let totalSkips: Int
    let totalMilliseconds: Int64

    var route: MusicRoute {
        .song(id: id, title: title, artist: artist)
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

// MARK: - Index

/// Read-only, all-history projection of the local handoffs used by artist, album
/// and song detail pages.
///
/// Sources stay separate and are never added together:
/// - `dashboard.json` (`DashboardStore`): Play Activity credited artist time and genres.
/// - `songs.json` (`SongsArchive`): opaque song IDs with monthly Daily Tracks plays/skips/time.
///   No album or genre is implied.
/// - `days.json` (`DayDetailArchive`): observed album + credited artist rows, dates,
///   heard titles and optional counters. Compilations can split by credited artist and
///   editions with the same title/artist can merge.
///
/// Artwork is deliberately not an input here: artwork matching never establishes identity.
struct MusicDetailIndex: Sendable {
    let dashboardStatus: MusicSourceStatus
    let songsStatus: MusicSourceStatus
    let daysStatus: MusicSourceStatus
    let dashboardEndDateISO: String?
    let songsThroughISO: String?
    let daysThroughISO: String?

    static let scopeNote = "Detail pages cover all recorded history, not the current Overview filter. Play Activity, Daily Tracks and day-detail totals come from different sources and are never added together."

    private struct TitleArtistKey: Hashable, Sendable {
        let title: String
        let artist: String
    }

    private struct AlbumKey: Hashable, Sendable {
        let title: String
        let artist: String?
    }

    private struct TrackAccumulator: Sendable {
        let titleDisplay: String
        var milliseconds: Int64 = 0
        var dates: Set<String> = []
        var rowCount: Int = 0
        var playSum: Int = 0
        var playMatched: Int = 0
        var skipSum: Int = 0
        var skipMatched: Int = 0
    }

    private struct AlbumAccumulator: Sendable {
        let titleDisplay: String
        let artistDisplay: String?
        var milliseconds: Int64 = 0
        var dates: Set<String> = []
        var rowCount: Int = 0
        var untitledRowCount: Int = 0
        var playSum: Int = 0
        var playMatched: Int = 0
        var skipSum: Int = 0
        var skipMatched: Int = 0
        var tracks: [String: TrackAccumulator] = [:]
    }

    private struct ObservedRow: Sendable {
        let date: String
        let title: String
        let titleNormalized: String
        let album: String?
        let albumNormalized: String?
        let artist: String?
        let artistNormalized: String?
        let milliseconds: Int64
        let plays: Int?
        let skips: Int?
    }

    private enum ObservedArtistConstraint {
        case any
        case exact(String)
        case uncredited
    }

    private let knownArtists: [String: String]
    private let artistActivityByKey: [String: MusicArtistPlayActivity]
    private let dashboardSpellingsByKey: [String: [String]]

    private let songsByID: [String: SongRecord]
    private let songsByTitleArtist: [TitleArtistKey: [SongRecord]]
    private let songsByTitle: [String: [SongRecord]]
    private let songsByArtistKey: [String: [SongRecord]]

    private let albums: [AlbumKey: AlbumAccumulator]
    private let albumKeysByTitle: [String: [AlbumKey]]
    private let albumKeysByArtist: [String: [AlbumKey]]

    private let observedByTitle: [String: [ObservedRow]]
    private let observedByTitleArtist: [TitleArtistKey: [ObservedRow]]
    private let observedArtistRowCounts: [String: Int]

    init(
        store: DashboardStore,
        songs: SongsArchive? = nil,
        days: DayDetailArchive? = nil,
        songsStatus: MusicSourceStatus = .missing,
        daysStatus: MusicSourceStatus = .missing
    ) {
        let dashboardAvailable = store.loadError == nil
        self.dashboardStatus = dashboardAvailable ? .available : .invalid
        self.dashboardEndDateISO = dashboardAvailable ? store.endDate.isoString : nil

        var resolvedSongsStatus = songsStatus
        var normalizedSongs: SongsArchive?
        if let songs {
            if let normalized = SongsArchive.normalized(songs) {
                normalizedSongs = normalized
                resolvedSongsStatus = .available
            } else {
                resolvedSongsStatus = .invalid
            }
        } else if resolvedSongsStatus == .available {
            resolvedSongsStatus = .missing
        }
        self.songsStatus = resolvedSongsStatus
        self.songsThroughISO = normalizedSongs?.through

        var resolvedDaysStatus = daysStatus
        var normalizedDays: DayDetailArchive?
        if let days {
            let through = days.playCoverage?.through ?? days.days.keys.max()
            if Self.throughCompatible(
                through,
                dashboardEndDateISO: dashboardAvailable ? store.endDate.isoString : nil
            ) {
                normalizedDays = days
                resolvedDaysStatus = .available
            } else {
                normalizedDays = nil
                resolvedDaysStatus = .invalid
            }
        } else if resolvedDaysStatus == .available {
            resolvedDaysStatus = .missing
        }
        self.daysStatus = resolvedDaysStatus
        if let normalizedDays {
            self.daysThroughISO = normalizedDays.playCoverage?.through ?? normalizedDays.days.keys.max()
        } else {
            self.daysThroughISO = nil
        }

        // MARK: Dashboard Play Activity artists and genres

        var activityAccumulators: [String: (display: String, ms: Int64, days: Set<Int>, genreMs: [Int: Int64], unknownGenre: Bool)] = [:]
        var spellings: [String: [String]] = [:]
        var known: [String: String] = [:]

        if dashboardAvailable {
            for idx in store.artistNames.indices where !store.artistIsUnknown[idx] {
                let display = store.artistNames[idx]
                guard let key = MusicIdentity.normalized(display) else { continue }
                if known[key] == nil { known[key] = display }
                var list = spellings[key] ?? []
                if !list.contains(display) { list.append(display) }
                spellings[key] = list
            }
            for entry in store.entries {
                let idx = entry.artistIndex
                guard idx >= 0, idx < store.artistNames.count, !store.artistIsUnknown[idx],
                      let key = MusicIdentity.normalized(store.artistNames[idx]) else { continue }
                var acc = activityAccumulators[key]
                    ?? (display: store.artistNames[idx], ms: 0, days: [], genreMs: [:], unknownGenre: false)
                acc.ms = SafeMath.saturatingAdd(acc.ms, entry.milliseconds)
                acc.days.insert(entry.daysAgo)
                let genreIdx = entry.genreIndex
                if genreIdx >= 0, genreIdx < store.genreNames.count, !store.genreIsUnknown[genreIdx] {
                    acc.genreMs[genreIdx] = SafeMath.saturatingAdd(acc.genreMs[genreIdx] ?? 0, entry.milliseconds)
                } else {
                    acc.unknownGenre = true
                }
                activityAccumulators[key] = acc
            }
        }

        var activityByKey: [String: MusicArtistPlayActivity] = [:]
        for (key, acc) in activityAccumulators {
            let daysAgo = acc.days.sorted()
            let first: String?
            let last: String?
            if let earliest = daysAgo.last, let latest = daysAgo.first {
                first = CivilDate.fromDayNumber(store.endDayNumber - earliest).isoString
                last = CivilDate.fromDayNumber(store.endDayNumber - latest).isoString
            } else {
                first = nil
                last = nil
            }
            let genres = acc.genreMs.compactMap { genreIdx, ms -> MusicGenreCredit? in
                guard genreIdx >= 0, genreIdx < store.genreNames.count, !store.genreIsUnknown[genreIdx] else {
                    return nil
                }
                return MusicGenreCredit(
                    name: store.genreNames[genreIdx],
                    milliseconds: ms,
                    share: acc.ms > 0 ? Double(ms) / Double(acc.ms) : 0
                )
            }.sorted { lhs, rhs in
                if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
                return lhs.name < rhs.name
            }
            activityByKey[key] = MusicArtistPlayActivity(
                creditedMilliseconds: acc.ms,
                activeDayCount: acc.days.count,
                firstDayISO: first,
                lastDayISO: last,
                topGenres: genres,
                hasUnknownGenreTime: acc.unknownGenre
            )
        }

        // MARK: Songs

        var byID: [String: SongRecord] = [:]
        var byTitleArtist: [TitleArtistKey: [SongRecord]] = [:]
        var byTitle: [String: [SongRecord]] = [:]
        var byArtist: [String: [SongRecord]] = [:]
        if let archive = normalizedSongs {
            for record in archive.songs {
                byID[record.id] = record
                guard let titleKey = MusicIdentity.normalized(record.title) else { continue }
                byTitle[titleKey, default: []].append(record)
                if let artistDisplay = record.displayArtist,
                   let artistKey = MusicIdentity.normalized(artistDisplay) {
                    byTitleArtist[TitleArtistKey(title: titleKey, artist: artistKey), default: []].append(record)
                    byArtist[artistKey, default: []].append(record)
                    if known[artistKey] == nil { known[artistKey] = artistDisplay }
                }
            }
        }

        // MARK: Day detail observed rows and album groups

        var builtAlbums: [AlbumKey: AlbumAccumulator] = [:]
        var observedRowsByTitle: [String: [ObservedRow]] = [:]
        var observedRowsByTitleArtist: [TitleArtistKey: [ObservedRow]] = [:]
        var artistRowCounts: [String: Int] = [:]

        if let days = normalizedDays {
            let sortedDates = days.days.keys.sorted()
            for date in sortedDates {
                guard let rows = days.days[date] else { continue }
                for row in rows {
                    let titleDisplay = MusicIdentity.display(row.title)
                    let titleKey = MusicIdentity.normalized(titleDisplay)
                    let albumDisplay = MusicIdentity.display(row.album)
                    let albumKey = MusicIdentity.normalized(albumDisplay)
                    let artistDisplay = MusicIdentity.display(row.artist)
                    let artistKey = MusicIdentity.normalized(artistDisplay)

                    if let artistDisplay, let artistKey {
                        if known[artistKey] == nil { known[artistKey] = artistDisplay }
                        artistRowCounts[artistKey] = SafeMath.saturatingAdd(artistRowCounts[artistKey] ?? 0, 1)
                    }

                    if let titleDisplay, let titleKey {
                        let observed = ObservedRow(
                            date: date,
                            title: titleDisplay,
                            titleNormalized: titleKey,
                            album: albumDisplay,
                            albumNormalized: albumKey,
                            artist: artistDisplay,
                            artistNormalized: artistKey,
                            milliseconds: row.milliseconds,
                            plays: row.plays,
                            skips: row.skips
                        )
                        observedRowsByTitle[titleKey, default: []].append(observed)
                        if let artistKey {
                            observedRowsByTitleArtist[TitleArtistKey(title: titleKey, artist: artistKey), default: []].append(observed)
                        }
                    }

                    guard let albumDisplay, let albumKey else { continue }
                    let key = AlbumKey(title: albumKey, artist: artistKey)
                    var acc = builtAlbums[key]
                        ?? AlbumAccumulator(titleDisplay: albumDisplay, artistDisplay: artistDisplay)
                    acc.milliseconds = SafeMath.saturatingAdd(acc.milliseconds, row.milliseconds)
                    acc.dates.insert(date)
                    acc.rowCount = SafeMath.saturatingAdd(acc.rowCount, 1)
                    if let plays = row.plays {
                        acc.playSum = SafeMath.saturatingAdd(acc.playSum, plays)
                        acc.playMatched = SafeMath.saturatingAdd(acc.playMatched, 1)
                    }
                    if let skips = row.skips {
                        acc.skipSum = SafeMath.saturatingAdd(acc.skipSum, skips)
                        acc.skipMatched = SafeMath.saturatingAdd(acc.skipMatched, 1)
                    }
                    if let titleDisplay, let titleKey {
                        var track = acc.tracks[titleKey] ?? TrackAccumulator(titleDisplay: titleDisplay)
                        track.milliseconds = SafeMath.saturatingAdd(track.milliseconds, row.milliseconds)
                        track.dates.insert(date)
                        track.rowCount = SafeMath.saturatingAdd(track.rowCount, 1)
                        if let plays = row.plays {
                            track.playSum = SafeMath.saturatingAdd(track.playSum, plays)
                            track.playMatched = SafeMath.saturatingAdd(track.playMatched, 1)
                        }
                        if let skips = row.skips {
                            track.skipSum = SafeMath.saturatingAdd(track.skipSum, skips)
                            track.skipMatched = SafeMath.saturatingAdd(track.skipMatched, 1)
                        }
                        acc.tracks[titleKey] = track
                    } else {
                        acc.untitledRowCount = SafeMath.saturatingAdd(acc.untitledRowCount, 1)
                    }
                    builtAlbums[key] = acc
                }
            }
        }

        var keysByTitle: [String: [AlbumKey]] = [:]
        var keysByArtist: [String: [AlbumKey]] = [:]
        for key in builtAlbums.keys {
            keysByTitle[key.title, default: []].append(key)
            if let artist = key.artist {
                keysByArtist[artist, default: []].append(key)
            }
        }

        self.knownArtists = known
        self.artistActivityByKey = activityByKey
        self.dashboardSpellingsByKey = spellings
        self.songsByID = byID
        self.songsByTitleArtist = byTitleArtist
        self.songsByTitle = byTitle
        self.songsByArtistKey = byArtist
        self.albums = builtAlbums
        self.albumKeysByTitle = keysByTitle
        self.albumKeysByArtist = keysByArtist
        self.observedByTitle = observedRowsByTitle
        self.observedByTitleArtist = observedRowsByTitleArtist
        self.observedArtistRowCounts = artistRowCounts
    }

    // MARK: Coverage summary

    var scopeLabel: String {
        var parts = ["All-history scope"]
        if dashboardStatus == .available, let end = dashboardEndDateISO {
            parts.append("Play Activity through \(end)")
        } else {
            parts.append("Play Activity unavailable")
        }
        if songsStatus == .available, let through = songsThroughISO {
            parts.append("Daily Tracks through \(through)")
        } else {
            parts.append("songs.json \(songsStatus.coverageWord)")
        }
        if daysStatus == .available {
            if let through = daysThroughISO {
                parts.append("Day detail through \(through)")
            } else {
                parts.append("Day detail available")
            }
        } else {
            parts.append("days.json \(daysStatus.coverageWord)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Browse inventory

    /// Artist rows for `ArtistsBrowseView`. Each source contributes only its own
    /// fields and is `nil` when unavailable; sources are never added together.
    var artistBrowseEntries: [MusicArtistBrowseEntry] {
        let dashboardAvailable = dashboardStatus == .available
        let songsAvailable = songsStatus == .available
        let daysAvailable = daysStatus == .available
        return knownArtists.map { key, displayName in
            let records = songsAvailable ? (songsByArtistKey[key] ?? []) : nil
            let playCount = records.map { records in
                records.reduce(0) { SafeMath.saturatingAdd($0, $1.totalPlays) }
            }
            let credited = dashboardAvailable
                ? (artistActivityByKey[key]?.creditedMilliseconds ?? 0)
                : nil
            let albumCount = daysAvailable ? (albumKeysByArtist[key]?.count ?? 0) : nil
            return MusicArtistBrowseEntry(
                name: displayName,
                creditedMilliseconds: credited,
                playCount: playCount,
                songCount: records?.count,
                albumCount: albumCount
            )
        }.sorted { lhs, rhs in
            let left = MusicIdentity.normalized(lhs.name) ?? lhs.name
            let right = MusicIdentity.normalized(rhs.name) ?? rhs.name
            if left != right { return left < right }
            return lhs.name < rhs.name
        }
    }

    /// Observed album rows for `AlbumsBrowseView`. Each observed title +
    /// credited artist group stays distinct; editions and uncredited albums are
    /// never merged.
    var albumBrowseEntries: [MusicAlbumBrowseEntry] {
        albums.map { _, acc in
            let rep = representativeSong(for: acc)
            return MusicAlbumBrowseEntry(
                title: acc.titleDisplay,
                artist: acc.artistDisplay,
                observedMilliseconds: acc.milliseconds,
                trackCount: acc.tracks.count,
                observedDayCount: acc.dates.count,
                representativeSongID: rep?.id,
                representativeSongTitle: rep?.title
            )
        }.sorted { lhs, rhs in
            if lhs.observedMilliseconds != rhs.observedMilliseconds {
                return lhs.observedMilliseconds > rhs.observedMilliseconds
            }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return (lhs.artist ?? "") < (rhs.artist ?? "")
        }
    }

    // MARK: Route factories (nil when a label is missing)

    func route(forArtist name: String?) -> MusicRoute? {
        MusicRoute.artistLink(name)
    }

    func route(forAlbumTitle title: String?, artist: String?) -> MusicRoute? {
        MusicRoute.creditedAlbum(title: title, artist: artist)
    }

    func route(forTitleOnlyAlbum title: String?) -> MusicRoute? {
        MusicRoute.titleOnlyAlbum(title)
    }

    func route(forSong record: SongRecord) -> MusicRoute {
        MusicRoute.songLink(record)
    }

    func route(forSongID id: String?, title: String?, artist: String?) -> MusicRoute? {
        MusicRoute.songLink(id: id, title: title, artist: artist)
    }

    // MARK: Page resolution

    func page(for route: MusicRoute) -> MusicDetailPage {
        switch route {
        case .artist(let name):
            return resolveArtist(name)
        case .album(let title, let artist, let artistIsKnown):
            return resolveAlbum(title: title, artist: artist, artistIsKnown: artistIsKnown)
        case .song(let id, let title, let artist):
            return resolveSong(id: id, title: title, artist: artist)
        }
    }

    // MARK: Artist

    private func resolveArtist(_ name: String?) -> MusicDetailPage {
        guard let query = MusicIdentity.display(name),
              let key = MusicIdentity.normalized(query) else {
            return .unavailable(MusicUnavailablePage(
                kind: .artist,
                query: MusicIdentity.display(name),
                reason: .invalidReference,
                title: "Artist not found",
                message: "No artist name is recorded for this link.",
                notes: []
            ))
        }

        let activity = dashboardStatus == .available ? artistActivityByKey[key] : nil
        let songRecords = (songsByArtistKey[key] ?? []).sorted(by: Self.songCatalogOrder)
        let songLinks = songRecords.map { record in
            MusicSongLink(
                id: record.id,
                title: record.title,
                artist: record.displayArtist,
                totalPlays: record.totalPlays,
                totalSkips: record.totalSkips,
                totalMilliseconds: record.totalMilliseconds,
                route: .songLink(record)
            )
        }
        let albumKeys = (albumKeysByArtist[key] ?? []).sorted(by: albumKeyOrder)
        let albumLinks = albumKeys.compactMap { albumLink(for: $0) }
        let displayName = knownArtists[key] ?? query

        let foundInDashboard = dashboardStatus == .available && activity != nil
        let foundInSongs = songsStatus == .available && !songRecords.isEmpty
        let foundInDays = daysStatus == .available
            && (!albumKeys.isEmpty || (observedArtistRowCounts[key] ?? 0) > 0)
        if !foundInDashboard && !foundInSongs && !foundInDays {
            let allUnavailable = dashboardStatus != .available && songsStatus != .available && daysStatus != .available
            let reason: MusicMissingReason = allUnavailable ? .sourcesUnavailable : .notFound
            let message = allUnavailable
                ? "Artist details are unavailable because dashboard.json, songs.json and days.json could not be read."
                : "No recorded artist in dashboard.json, songs.json, or days.json matches \"\(displayName)\"."
            return .unavailable(MusicUnavailablePage(
                kind: .artist,
                query: displayName,
                reason: reason,
                title: allUnavailable ? "Artist unavailable" : "Artist not found",
                message: message,
                notes: sourceStatusNotes()
            ))
        }

        var notes: [String] = []
        if dashboardStatus != .available {
            notes.append("Play Activity is unavailable: dashboard.json could not be loaded.")
        } else if activity == nil {
            notes.append("No credited Play Activity rows match this artist in dashboard.json.")
        }
        if songsStatus != .available {
            notes.append("Daily Tracks songs are unavailable: \(songsStatus.description(for: "songs.json"))")
        }
        if daysStatus != .available {
            notes.append("Observed albums are unavailable: \(daysStatus.description(for: "days.json"))")
        }
        if let activity, activity.hasUnknownGenreTime {
            notes.append("Some credited Play Activity rows for this artist have no genre tag.")
        }
        if let spellings = dashboardSpellingsByKey[key], spellings.count > 1 {
            notes.append("Matched multiple Play Activity spellings: \(spellings.joined(separator: ", ")).")
        }
        notes.append("Play Activity credited time and Daily Tracks song totals come from different sources and are not added together.")

        return .artist(MusicArtistPage(
            name: displayName,
            route: .artist(name: displayName),
            playActivity: activity,
            songs: songLinks,
            albums: albumLinks,
            dashboardStatus: dashboardStatus,
            songsStatus: songsStatus,
            daysStatus: daysStatus,
            notes: notes
        ))
    }

    private func albumKeyOrder(_ lhs: AlbumKey, _ rhs: AlbumKey) -> Bool {
        guard let left = albums[lhs], let right = albums[rhs] else { return lhs.title < rhs.title }
        if left.milliseconds != right.milliseconds { return left.milliseconds > right.milliseconds }
        if left.titleDisplay != right.titleDisplay { return left.titleDisplay < right.titleDisplay }
        return (left.artistDisplay ?? "") < (right.artistDisplay ?? "")
    }

    // MARK: Album

    private func resolveAlbum(title: String?, artist: String?, artistIsKnown: Bool) -> MusicDetailPage {
        guard let titleDisplay = MusicIdentity.display(title),
              let titleKey = MusicIdentity.normalized(titleDisplay) else {
            return .unavailable(MusicUnavailablePage(
                kind: .album,
                query: MusicIdentity.display(title),
                reason: .invalidReference,
                title: "Album not found",
                message: "No album title is recorded for this link.",
                notes: []
            ))
        }

        guard daysStatus == .available else {
            return .unavailable(MusicUnavailablePage(
                kind: .album,
                query: titleDisplay,
                reason: .sourcesUnavailable,
                title: "Album unavailable",
                message: "Album detail requires days.json beside dashboard.json. \(daysStatus.description(for: "days.json"))",
                notes: ["Dashboard play totals do not include album credits; album pages are built only from observed day-detail rows."]
            ))
        }

        if !artistIsKnown {
            let keys = (albumKeysByTitle[titleKey] ?? []).sorted(by: albumKeyOrder)
            if keys.isEmpty {
                return .unavailable(MusicUnavailablePage(
                    kind: .album,
                    query: titleDisplay,
                    reason: .notFound,
                    title: "Album not found",
                    message: "No observed album named \"\(titleDisplay)\" appears in days.json.",
                    notes: []
                ))
            }
            if keys.count == 1 {
                return .album(makeAlbumPage(for: keys[0]))
            }
            let candidates = keys.compactMap { key -> MusicAlbumCandidate? in
                guard let acc = albums[key] else { return nil }
                return MusicAlbumCandidate(
                    title: acc.titleDisplay,
                    artist: acc.artistDisplay,
                    observedMilliseconds: acc.milliseconds,
                    observedDayCount: acc.dates.count,
                    trackCount: acc.tracks.count
                )
            }
            return .albumChoices(title: titleDisplay, candidates: candidates)
        }

        let artistDisplay = MusicIdentity.display(artist)
        let artistKey = MusicIdentity.normalized(artistDisplay)
        let key = AlbumKey(title: titleKey, artist: artistKey)
        guard albums[key] != nil else {
            let message: String
            if let artistDisplay {
                message = "No observed days.json rows match album \"\(titleDisplay)\" credited to \"\(artistDisplay)\"."
            } else {
                message = "No observed days.json rows match an album named \"\(titleDisplay)\" with no credited artist."
            }
            return .unavailable(MusicUnavailablePage(
                kind: .album,
                query: titleDisplay,
                reason: .notFound,
                title: "Album not found",
                message: message,
                notes: []
            ))
        }
        return .album(makeAlbumPage(for: key))
    }

    private func representativeSong(for acc: AlbumAccumulator) -> SongRecord? {
        guard songsStatus == .available else { return nil }
        let ordered = acc.tracks.values.sorted { lhs, rhs in
            if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds > rhs.milliseconds }
            return lhs.titleDisplay < rhs.titleDisplay
        }
        for track in ordered {
            switch songMatches(titleDisplay: track.titleDisplay, artist: acc.artistDisplay, uncreditedOnly: acc.artistDisplay == nil) {
            case .one(let record):
                return record
            case .many(let records):
                if let best = records.max(by: {
                    if $0.totalPlays != $1.totalPlays { return $0.totalPlays < $1.totalPlays }
                    return $0.totalMilliseconds < $1.totalMilliseconds
                }) {
                    return best
                }
            case .none:
                continue
            }
        }
        return nil
    }

    private func albumLink(for key: AlbumKey) -> MusicAlbumLink? {
        guard let acc = albums[key] else { return nil }
        let rep = representativeSong(for: acc)
        return MusicAlbumLink(
            title: acc.titleDisplay,
            artist: acc.artistDisplay,
            observedMilliseconds: acc.milliseconds,
            observedDayCount: acc.dates.count,
            trackCount: acc.tracks.count,
            route: .album(title: acc.titleDisplay, artist: acc.artistDisplay, artistIsKnown: true),
            representativeSongID: rep?.id,
            representativeSongTitle: rep?.title
        )
    }

    private func makeAlbumPage(for key: AlbumKey) -> MusicAlbumPage {
        let acc = albums[key] ?? AlbumAccumulator(titleDisplay: key.title, artistDisplay: key.artist)
        let tracks = acc.tracks.values.map { track -> MusicAlbumTrack in
            let dates = track.dates.sorted()
            return MusicAlbumTrack(
                title: track.titleDisplay,
                observedMilliseconds: track.milliseconds,
                observedDayCount: track.dates.count,
                firstObservedDate: dates.first ?? "",
                lastObservedDate: dates.last ?? "",
                plays: Self.coverage(sum: track.playSum, matched: track.playMatched, total: track.rowCount),
                skips: Self.coverage(sum: track.skipSum, matched: track.skipMatched, total: track.rowCount),
                songResolution: trackResolution(title: track.titleDisplay, artist: acc.artistDisplay)
            )
        }.sorted { lhs, rhs in
            if lhs.observedMilliseconds != rhs.observedMilliseconds {
                return lhs.observedMilliseconds > rhs.observedMilliseconds
            }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.firstObservedDate < rhs.firstObservedDate
        }
        let dates = acc.dates.sorted()
        let plays = Self.coverage(sum: acc.playSum, matched: acc.playMatched, total: acc.rowCount)
        let skips = Self.coverage(sum: acc.skipSum, matched: acc.skipMatched, total: acc.rowCount)

        var notes: [String] = []
        if songsStatus != .available {
            notes.append("Song links are unavailable: \(songsStatus.description(for: "songs.json"))")
        }
        if acc.untitledRowCount > 0 {
            let noun = acc.untitledRowCount == 1 ? "row" : "rows"
            notes.append("\(acc.untitledRowCount) \(noun) in this album have no title; they are included in observed time and counters but are not listed as tracks.")
        }
        if plays.state != .complete || skips.state != .complete {
            notes.append("Some day-detail rows lack Daily Tracks play counters; missing counters are shown as not covered, never as zero.")
        }
        notes.append("Observed albums group days.json rows by album title and credited artist. Compilations can split across credited artists, and editions with the same title and credited artist can merge.")

        return MusicAlbumPage(
            title: acc.titleDisplay,
            artist: acc.artistDisplay,
            artistRoute: acc.artistDisplay.flatMap { MusicRoute.artistLink($0) },
            observedMilliseconds: acc.milliseconds,
            observedDayCount: acc.dates.count,
            firstObservedDate: dates.first ?? "",
            lastObservedDate: dates.last ?? "",
            rowCount: acc.rowCount,
            untitledRowCount: acc.untitledRowCount,
            plays: plays,
            skips: skips,
            tracks: tracks,
            route: .album(title: acc.titleDisplay, artist: acc.artistDisplay, artistIsKnown: true),
            songsStatus: songsStatus,
            daysStatus: daysStatus,
            notes: notes
        )
    }

    private func trackResolution(title: String, artist: String?) -> MusicTrackSongResolution {
        guard songsStatus == .available else { return .songsUnavailable(songsStatus) }
        switch songMatches(titleDisplay: title, artist: artist, uncreditedOnly: artist == nil) {
        case .none:
            return .notInSongs
        case .one(let record):
            return .resolved(
                id: record.id,
                title: record.title,
                artist: record.displayArtist,
                route: .songLink(record)
            )
        case .many(let records):
            return .ambiguous(
                route: .song(id: nil, title: title, artist: artist),
                candidateCount: records.count
            )
        }
    }

    // MARK: Song

    private enum SongMatch {
        case none
        case one(SongRecord)
        case many([SongRecord])
    }

    private func songMatches(titleDisplay: String, artist: String?, uncreditedOnly: Bool = false) -> SongMatch {
        guard let titleKey = MusicIdentity.normalized(titleDisplay) else { return .none }
        let matches: [SongRecord]
        if let artistKey = MusicIdentity.normalized(artist) {
            matches = songsByTitleArtist[TitleArtistKey(title: titleKey, artist: artistKey)] ?? []
        } else if uncreditedOnly {
            matches = (songsByTitle[titleKey] ?? []).filter { $0.displayArtist == nil }
        } else {
            matches = songsByTitle[titleKey] ?? []
        }
        if matches.isEmpty { return .none }
        if matches.count == 1 { return .one(matches[0]) }
        return .many(matches.sorted(by: Self.songCandidateOrder))
    }

    private func resolveSong(id: String?, title: String?, artist: String?) -> MusicDetailPage {
        let trimmedID = MusicIdentity.display(id)
        let titleDisplay = MusicIdentity.display(title)
        let artistDisplay = MusicIdentity.display(artist)

        if songsStatus == .available, let trimmedID, let record = songsByID[trimmedID] {
            return .song(makeSongPage(record: record, routeNotes: []))
        }

        if let titleDisplay {
            if songsStatus == .available {
                switch songMatches(titleDisplay: titleDisplay, artist: artistDisplay) {
                case .one(let record):
                    var notes: [String] = []
                    if let trimmedID, songsByID[trimmedID] == nil {
                        let basis = artistDisplay == nil ? "unique title" : "title and artist"
                        notes.append("Song ID \"\(trimmedID)\" is not in songs.json; this page matched by \(basis).")
                    }
                    return .song(makeSongPage(record: record, routeNotes: notes))
                case .many(let records):
                    return .songChoices(
                        title: titleDisplay,
                        artist: artistDisplay,
                        candidates: records.map(Self.songCandidate)
                    )
                case .none:
                    if let partial = partialSongPage(title: titleDisplay, artist: artistDisplay, idNote: trimmedID.map { "Song ID \"\($0)\" is not in songs.json." }) {
                        return partial
                    }
                    let suffix = artistDisplay.map { " by \($0)" } ?? ""
                    let idPrefix = trimmedID.map { "Song ID \"\($0)\" was not found. " } ?? ""
                    return .unavailable(MusicUnavailablePage(
                        kind: .song,
                        query: titleDisplay,
                        reason: .notFound,
                        title: "Song not found",
                        message: "\(idPrefix)No song in songs.json matches \"\(titleDisplay)\"\(suffix) and no day-detail rows match it.",
                        notes: []
                    ))
                }
            } else {
                if let partial = partialSongPage(title: titleDisplay, artist: artistDisplay, idNote: nil) {
                    return partial
                }
                let suffix = artistDisplay.map { " by \($0)" } ?? ""
                return .unavailable(MusicUnavailablePage(
                    kind: .song,
                    query: titleDisplay,
                    reason: .sourcesUnavailable,
                    title: "Song unavailable",
                    message: "\(songsStatus.description(for: "songs.json")) No day-detail rows match \"\(titleDisplay)\"\(suffix) either.",
                    notes: [daysStatus.description(for: "days.json")]
                ))
            }
        }

        if let trimmedID {
            if songsStatus == .available {
                return .unavailable(MusicUnavailablePage(
                    kind: .song,
                    query: trimmedID,
                    reason: .notFound,
                    title: "Song not found",
                    message: "No song in songs.json has ID \"\(trimmedID)\".",
                    notes: []
                ))
            }
            return .unavailable(MusicUnavailablePage(
                kind: .song,
                query: trimmedID,
                reason: .sourcesUnavailable,
                title: "Song unavailable",
                message: "Song ID \"\(trimmedID)\" cannot be resolved because \(songsStatus.description(for: "songs.json"))",
                notes: []
            ))
        }

        return .unavailable(MusicUnavailablePage(
            kind: .song,
            query: nil,
            reason: .invalidReference,
            title: "Song not found",
            message: "No song ID or title is recorded for this link.",
            notes: []
        ))
    }

    private func makeSongPage(record: SongRecord, routeNotes: [String]) -> MusicSongPage {
        let artistDisplay = record.displayArtist
        var notes = routeNotes
        var observed: MusicObservedSong?
        if daysStatus == .available {
            let constraint: ObservedArtistConstraint
            if let artistDisplay, let artistKey = MusicIdentity.normalized(artistDisplay) {
                constraint = .exact(artistKey)
            } else {
                constraint = .uncredited
            }
            let rows = observedRows(title: record.title, constraint: constraint)
            observed = makeObservedSong(rows: rows)
            if observed != nil {
                notes.append("Observed day-detail rows are shown separately and are not added to Daily Tracks totals.")
            }
        } else {
            notes.append("Observed day-detail rows are unavailable: \(daysStatus.description(for: "days.json"))")
        }
        return MusicSongPage(
            title: record.title,
            artist: artistDisplay,
            artistRoute: artistDisplay.flatMap { MusicRoute.artistLink($0) },
            record: record,
            route: .songLink(record),
            songsStatus: songsStatus,
            daysStatus: daysStatus,
            observed: observed,
            notes: notes
        )
    }

    private func partialSongPage(title: String, artist: String?, idNote: String?) -> MusicDetailPage? {
        guard daysStatus == .available else { return nil }
        guard let titleKey = MusicIdentity.normalized(title) else { return nil }
        let rows: [ObservedRow]
        if let artistDisplay = artist, let artistKey = MusicIdentity.normalized(artistDisplay) {
            rows = observedByTitleArtist[TitleArtistKey(title: titleKey, artist: artistKey)] ?? []
        } else {
            rows = observedByTitle[titleKey] ?? []
        }
        guard !rows.isEmpty else { return nil }

        let distinctArtistKeys = Set(rows.map { $0.artistNormalized ?? "\u{0}" })
        if artist == nil && distinctArtistKeys.count > 1 {
            return .unavailable(MusicUnavailablePage(
                kind: .song,
                query: title,
                reason: .ambiguous,
                title: "Multiple observed songs match",
                message: "Multiple day-detail rows share the title \"\(title)\" with different artist credits, and songs.json does not provide a matching song to disambiguate them.",
                notes: [daysStatus.description(for: "days.json")]
            ))
        }

        let observed = makeObservedSong(rows: rows)
        let resolvedArtist: String?
        if let artist {
            resolvedArtist = MusicIdentity.display(artist)
        } else if distinctArtistKeys.count == 1 {
            resolvedArtist = rows.compactMap(\.artist).first
        } else {
            resolvedArtist = nil
        }

        var notes: [String] = []
        if let idNote { notes.append(idNote) }
        notes.append("This song is not in songs.json; showing observed day-detail rows only.")
        notes.append("Observed day-detail rows are not added to Daily Tracks totals.")
        if songsStatus != .available {
            notes.append(songsStatus.description(for: "songs.json"))
        }

        return .song(MusicSongPage(
            title: title,
            artist: resolvedArtist,
            artistRoute: resolvedArtist.flatMap { MusicRoute.artistLink($0) },
            record: nil,
            route: .song(id: nil, title: title, artist: resolvedArtist),
            songsStatus: songsStatus,
            daysStatus: daysStatus,
            observed: observed,
            notes: notes
        ))
    }

    private func observedRows(title: String, constraint: ObservedArtistConstraint) -> [ObservedRow] {
        guard let titleKey = MusicIdentity.normalized(title) else { return [] }
        switch constraint {
        case .any:
            return observedByTitle[titleKey] ?? []
        case .exact(let artistKey):
            return observedByTitleArtist[TitleArtistKey(title: titleKey, artist: artistKey)] ?? []
        case .uncredited:
            return (observedByTitle[titleKey] ?? []).filter { $0.artistNormalized == nil }
        }
    }

    private func makeObservedSong(rows: [ObservedRow]) -> MusicObservedSong? {
        guard !rows.isEmpty else { return nil }
        var total: Int64 = 0
        var dateSet = Set<String>()
        var playSum = 0, playMatched = 0
        var skipSum = 0, skipMatched = 0
        var missingAlbumRows = 0

        struct ObservedAlbumAccumulator {
            let title: String
            let artist: String?
            var milliseconds: Int64 = 0
            var dates: Set<String> = []
            var titles: Set<String> = []
        }
        struct ObservedAlbumKey: Hashable {
            let title: String
            let artist: String?
        }
        var groups: [ObservedAlbumKey: ObservedAlbumAccumulator] = [:]

        for row in rows {
            total = SafeMath.saturatingAdd(total, row.milliseconds)
            dateSet.insert(row.date)
            if let plays = row.plays {
                playSum = SafeMath.saturatingAdd(playSum, plays)
                playMatched = SafeMath.saturatingAdd(playMatched, 1)
            }
            if let skips = row.skips {
                skipSum = SafeMath.saturatingAdd(skipSum, skips)
                skipMatched = SafeMath.saturatingAdd(skipMatched, 1)
            }
            if let album = row.album, let albumKey = row.albumNormalized {
                let groupKey = ObservedAlbumKey(title: albumKey, artist: row.artistNormalized)
                var group = groups[groupKey]
                    ?? ObservedAlbumAccumulator(title: album, artist: row.artist)
                group.milliseconds = SafeMath.saturatingAdd(group.milliseconds, row.milliseconds)
                group.dates.insert(row.date)
                group.titles.insert(row.titleNormalized)
                groups[groupKey] = group
            } else {
                missingAlbumRows = SafeMath.saturatingAdd(missingAlbumRows, 1)
            }
        }

        let albumLinks = groups.values.map { group -> MusicAlbumLink in
            MusicAlbumLink(
                title: group.title,
                artist: group.artist,
                observedMilliseconds: group.milliseconds,
                observedDayCount: group.dates.count,
                trackCount: group.titles.count,
                route: .album(title: group.title, artist: group.artist, artistIsKnown: true)
            )
        }.sorted { lhs, rhs in
            if lhs.observedMilliseconds != rhs.observedMilliseconds {
                return lhs.observedMilliseconds > rhs.observedMilliseconds
            }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return (lhs.artist ?? "") < (rhs.artist ?? "")
        }

        let dates = dateSet.sorted(by: >)
        return MusicObservedSong(
            observedMilliseconds: total,
            observedDayCount: dateSet.count,
            firstObservationDate: dateSet.min(),
            lastObservationDate: dateSet.max(),
            observationDates: dates,
            plays: Self.coverage(sum: playSum, matched: playMatched, total: rows.count),
            skips: Self.coverage(sum: skipSum, matched: skipMatched, total: rows.count),
            albums: albumLinks,
            rowsWithMissingAlbum: missingAlbumRows
        )
    }

    // MARK: Helpers

    static func throughCompatible(_ through: String?, dashboardEndDateISO: String?) -> Bool {
        guard let through, !through.isEmpty else { return true }
        guard let throughDay = CivilDate.parseISO(through), CivilDate.isSupported(throughDay) else {
            return false
        }
        guard let dashboardEndDateISO,
              let endDay = CivilDate.parseISO(dashboardEndDateISO),
              CivilDate.isSupported(endDay) else {
            return true
        }
        return throughDay.dayNumber <= endDay.dayNumber
    }

    private static func coverage(sum: Int, matched: Int, total: Int) -> MusicCounterCoverage {
        MusicCounterCoverage(value: matched > 0 ? sum : nil, matchedRows: matched, totalRows: total)
    }

    private static func songCatalogOrder(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
        if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
        if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        return lhs.id < rhs.id
    }

    private static func songCandidateOrder(_ lhs: SongRecord, _ rhs: SongRecord) -> Bool {
        if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
        if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        return lhs.id < rhs.id
    }

    private static func songCandidate(_ record: SongRecord) -> MusicSongCandidate {
        MusicSongCandidate(
            id: record.id,
            title: record.title,
            artist: record.displayArtist,
            totalPlays: record.totalPlays,
            totalSkips: record.totalSkips,
            totalMilliseconds: record.totalMilliseconds
        )
    }

    private func sourceStatusNotes() -> [String] {
        var notes: [String] = []
        if dashboardStatus != .available { notes.append("dashboard.json could not be loaded.") }
        if songsStatus != .available { notes.append(songsStatus.description(for: "songs.json")) }
        if daysStatus != .available { notes.append(daysStatus.description(for: "days.json")) }
        return notes
    }
}

// MARK: - Snapshot-aware async loader

enum MusicDetailLoadResult: Sendable {
    case loaded(MusicDetailIndex)
    case stale
    case cancelled
}

struct MusicDetailFileStamp: Hashable, Sendable {
    let path: String
    let device: UInt64
    let inode: UInt64
    let byteSize: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    init?(path: String?) {
        guard let path else { return nil }
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        self.path = path
        self.device = UInt64(info.st_dev)
        self.inode = UInt64(info.st_ino)
        self.byteSize = Int64(info.st_size)
        self.modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        self.modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
    }
}

private struct MusicDetailSnapshotKey: Hashable, Sendable {
    let dashboardPath: String?
    let dashboardEndDateISO: String
    let dashboard: MusicDetailFileStamp?
    let songs: MusicDetailFileStamp?
    let days: MusicDetailFileStamp?

    init(store: DashboardStore, path: String?) {
        let resolved = path ?? store.sourcePath
        dashboardPath = resolved
        dashboardEndDateISO = store.endDate.isoString
        if let resolved, URL(fileURLWithPath: resolved).lastPathComponent == "dashboard.json" {
            dashboard = MusicDetailFileStamp(path: resolved)
            songs = MusicDetailFileStamp(path: SongsArchive.siblingURL(beside: resolved)?.path)
            days = MusicDetailFileStamp(path: DayDetailArchive.siblingURL(beside: resolved)?.path)
        } else {
            dashboard = nil
            songs = nil
            days = nil
        }
    }
}

private enum MusicDetailFileLoader {
    static func loadSongs(at url: URL?) -> (SongsArchive?, MusicSourceStatus) {
        guard let url else { return (nil, .missing) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return (nil, .missing)
        }
        guard !isDirectory.boolValue,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let raw = try? JSONDecoder().decode(SongsArchive.self, from: data),
              let normalized = SongsArchive.normalized(raw, checkCancellation: true),
              HandoffContract.throughCompatibleWithDashboard(normalized.through, inDirectoryOf: url) else {
            return (nil, .invalid)
        }
        return (normalized, .available)
    }

    static func loadDays(at url: URL?) -> (DayDetailArchive?, MusicSourceStatus) {
        guard let url else { return (nil, .missing) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return (nil, .missing)
        }
        guard !isDirectory.boolValue,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let archive = DayDetailArchive.decode(data),
              Self.daysThroughCompatible(archive, inDirectoryOf: url) else {
            return (nil, .invalid)
        }
        return (archive, .available)
    }

    private static func daysThroughCompatible(_ archive: DayDetailArchive, inDirectoryOf url: URL) -> Bool {
        let through = archive.playCoverage?.through ?? archive.days.keys.max()
        guard let through, !through.isEmpty else { return true }
        return HandoffContract.throughCompatibleWithDashboard(through, inDirectoryOf: url)
    }
}

/// Coalescing, bounded loader that builds one `MusicDetailIndex` off the main
/// actor per source snapshot. Atomic file replacement changes the snapshot key
/// and never caches or returns a stale build.
actor MusicDetailIndexCache {
    static let shared = MusicDetailIndexCache()

    private var cachedKey: MusicDetailSnapshotKey?
    private var cachedIndex: MusicDetailIndex?
    private var inFlight: [MusicDetailSnapshotKey: Task<MusicDetailIndex?, Never>] = [:]
    private var decodesStarted = 0
    private var cacheEpoch = 0

    func clear() {
        cacheEpoch &+= 1
        cachedKey = nil
        cachedIndex = nil
        let tasks = Array(inFlight.values)
        inFlight.removeAll()
        for task in tasks { task.cancel() }
    }

    func cachedEntryCount() -> Int { cachedIndex == nil ? 0 : 1 }
    func decodeStartCount() -> Int { decodesStarted }

    func load(store: DashboardStore, beside path: String? = nil) async -> MusicDetailLoadResult {
        await load(store: store, beside: path, attempt: 0)
    }

    private func load(store: DashboardStore, beside path: String?, attempt: Int) async -> MusicDetailLoadResult {
        if Task.isCancelled { return .cancelled }
        let key = MusicDetailSnapshotKey(store: store, path: path)
        if key == cachedKey, let cachedIndex {
            return .loaded(cachedIndex)
        }
        if let existing = inFlight[key] {
            return await awaitShared(existing, key: key, epoch: cacheEpoch, store: store, path: path, attempt: attempt)
        }

        let resolvedPath = path ?? store.sourcePath
        let songsURL = resolvedPath.flatMap { SongsArchive.siblingURL(beside: $0) }
        let daysURL = resolvedPath.flatMap { DayDetailArchive.siblingURL(beside: $0) }
        let epoch = cacheEpoch
        decodesStarted += 1
        let task = Task.detached(priority: .userInitiated) { () -> MusicDetailIndex? in
            if Task.isCancelled { return nil }
            let songsResult = MusicDetailFileLoader.loadSongs(at: songsURL)
            if Task.isCancelled { return nil }
            let daysResult = MusicDetailFileLoader.loadDays(at: daysURL)
            if Task.isCancelled { return nil }
            let index = MusicDetailIndex(
                store: store,
                songs: songsResult.0,
                days: daysResult.0,
                songsStatus: songsResult.1,
                daysStatus: daysResult.1
            )
            return Task.isCancelled ? nil : index
        }
        inFlight[key] = task
        return await awaitShared(task, key: key, epoch: epoch, store: store, path: path, attempt: attempt)
    }

    /// Waits for a shared build without cancelling it when one waiter goes away:
    /// other callers may still need the same snapshot. The result is cached when
    /// the snapshot is still current, even if this waiter was cancelled.
    private func awaitShared(
        _ task: Task<MusicDetailIndex?, Never>,
        key: MusicDetailSnapshotKey,
        epoch: Int,
        store: DashboardStore,
        path: String?,
        attempt: Int
    ) async -> MusicDetailLoadResult {
        let built = await task.value
        if inFlight[key] == task { inFlight.removeValue(forKey: key) }
        guard let built else {
            return Task.isCancelled ? .cancelled : .stale
        }
        guard epoch == cacheEpoch else {
            return Task.isCancelled ? .cancelled : .stale
        }
        let currentKey = MusicDetailSnapshotKey(store: store, path: path)
        guard currentKey == key else {
            if Task.isCancelled { return .cancelled }
            if attempt < 2 {
                return await load(store: store, beside: path, attempt: attempt + 1)
            }
            return .stale
        }
        cachedKey = key
        cachedIndex = built
        if Task.isCancelled { return .cancelled }
        return .loaded(built)
    }
}
