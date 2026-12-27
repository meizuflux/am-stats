import Foundation

// MARK: - Index

/// Read-only, all-history projection of the local handoffs used by artist, album
/// and song detail pages.
///
/// Sources stay separate and are never added together:
/// - Play Activity (`DashboardStore`): credited artist time and genres.
/// - `listening.duckdb` songs tables (`SongsArchive`): opaque song IDs with monthly
///   Daily Tracks plays/skips/time. No album or genre is implied.
/// - `listening.duckdb` `day_detail` rows: observed album + credited artist rows, dates,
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
    /// Observed day-detail time whose rows have no album credit, including rows
    /// that also lack a title and therefore appear on no album or song page.
    let missingAlbumMilliseconds: Int64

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
        var untitledMilliseconds: Int64 = 0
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

    private struct ScopedAlbumRow: Sendable {
        let date: String
        let title: String?
        let titleNormalized: String?
        let milliseconds: Int64
        let plays: Int?
        let skips: Int?
    }

    private let albums: [AlbumKey: AlbumAccumulator]
    private let albumRowsByKey: [AlbumKey: [ScopedAlbumRow]]
    private let albumKeysByTitle: [String: [AlbumKey]]
    private let albumKeysByArtist: [String: [AlbumKey]]

    private let observedByTitle: [String: [ObservedRow]]
    private let observedByTitleArtist: [TitleArtistKey: [ObservedRow]]
    private let observedArtistRowCounts: [String: Int]

    private var precomputedArtistBrowseEntries: [MusicArtistBrowseEntry] = []
    private var precomputedAlbumBrowseEntries: [MusicAlbumBrowseEntry] = []
    private var representativeSongsByAlbum: [AlbumKey: SongRecord] = [:]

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
            let through = days.days.keys.max()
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
            self.daysThroughISO = normalizedDays.days.keys.max()
        } else {
            self.daysThroughISO = nil
        }

        // MARK: Dashboard Play Activity artists and genres

        // Repeated identity strings across songs and day-detail rows are folded
        // once per raw value. Empty string is a safe sentinel because display
        // and normalized identities are never empty when non-nil.
        var displayCache: [String: String] = [:]
        var normalizedCache: [String: String] = [:]
        func cachedDisplay(_ raw: String?) -> String? {
            guard let raw else { return nil }
            if let cached = displayCache[raw] {
                return cached.isEmpty ? nil : cached
            }
            let value = MusicIdentity.display(raw)
            displayCache[raw] = value ?? ""
            return value
        }
        func cachedNormalized(_ raw: String?) -> String? {
            guard let raw else { return nil }
            if let cached = normalizedCache[raw] {
                return cached.isEmpty ? nil : cached
            }
            let value = MusicIdentity.normalized(raw)
            normalizedCache[raw] = value ?? ""
            return value
        }

        struct ActivityAccumulator {
            let display: String
            var ms: Int64 = 0
            var days = Set<Int>()
            var genreMs: [Int: Int64] = [:]
            var unknownGenre = false

            mutating func add(milliseconds: Int64, daysAgo: Int, genre: Int?) {
                ms = SafeMath.saturatingAdd(ms, milliseconds)
                days.insert(daysAgo)
                if let genre {
                    genreMs[genre] = SafeMath.saturatingAdd(genreMs[genre] ?? 0, milliseconds)
                } else {
                    unknownGenre = true
                }
            }
        }
        var activityAccumulators: [String: ActivityAccumulator] = [:]
        var spellings: [String: [String]] = [:]
        var known: [String: String] = [:]

        if dashboardAvailable {
            var artistKeys = [String?](repeating: nil, count: store.artistNames.count)
            for idx in store.artistNames.indices where !store.artistIsUnknown[idx] {
                let display = store.artistNames[idx]
                guard let key = cachedNormalized(display) else { continue }
                artistKeys[idx] = key
                if known[key] == nil { known[key] = display }
                var list = spellings[key] ?? []
                if !list.contains(display) { list.append(display) }
                spellings[key] = list
            }
            var indexedActivity = store.artistNames.map { ActivityAccumulator(display: $0) }
            var hasActivity = [Bool](repeating: false, count: store.artistNames.count)
            for entry in store.entries {
                let idx = entry.artistIndex
                guard artistKeys.indices.contains(idx), artistKeys[idx] != nil else { continue }
                let genreIdx = entry.genreIndex
                let knownGenre = store.genreNames.indices.contains(genreIdx) && !store.genreIsUnknown[genreIdx]
                hasActivity[idx] = true
                indexedActivity[idx].add(
                    milliseconds: entry.milliseconds,
                    daysAgo: entry.daysAgo,
                    genre: knownGenre ? genreIdx : nil
                )
            }
            activityAccumulators.reserveCapacity(artistKeys.count)
            for idx in indexedActivity.indices where hasActivity[idx] {
                guard let key = artistKeys[idx] else { continue }
                let source = indexedActivity[idx]
                if var merged = activityAccumulators[key] {
                    merged.ms = SafeMath.saturatingAdd(merged.ms, source.ms)
                    merged.days.formUnion(source.days)
                    for (genreIdx, ms) in source.genreMs {
                        merged.genreMs[genreIdx] = SafeMath.saturatingAdd(merged.genreMs[genreIdx] ?? 0, ms)
                    }
                    merged.unknownGenre = merged.unknownGenre || source.unknownGenre
                    activityAccumulators[key] = merged
                } else {
                    activityAccumulators[key] = source
                }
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

        // Raw archive rows remain distinct inputs; only confirmed recording
        // groups supplied by `groupedByRecording` become detail rows. Every
        // original member ID resolves to its confirmed group while the group
        // retains the exact sorted member identities.
        var byID: [String: SongRecord] = [:]
        var byTitleArtist: [TitleArtistKey: [SongRecord]] = [:]
        var byTitle: [String: [SongRecord]] = [:]
        var byArtist: [String: [SongRecord]] = [:]
        if let archive = normalizedSongs {
            let groupedSongs = SongRecord.groupedByRecording(archive.songs)
            for record in groupedSongs {
                byID[record.id] = record
                let memberIDs = record.memberIDs.isEmpty ? [record.id] : record.memberIDs
                for memberID in memberIDs {
                    byID[memberID] = record
                }
                guard let titleKey = cachedNormalized(record.title) else { continue }
                byTitle[titleKey, default: []].append(record)
                if let artistDisplay = cachedDisplay(record.artist),
                   let artistKey = cachedNormalized(artistDisplay) {
                    byTitleArtist[TitleArtistKey(title: titleKey, artist: artistKey), default: []].append(record)
                    byArtist[artistKey, default: []].append(record)
                    if known[artistKey] == nil { known[artistKey] = artistDisplay }
                }
            }
        }

        // MARK: Day detail observed rows and album groups

        var builtAlbums: [AlbumKey: AlbumAccumulator] = [:]
        var builtAlbumRows: [AlbumKey: [ScopedAlbumRow]] = [:]
        var observedRowsByTitle: [String: [ObservedRow]] = [:]
        var observedRowsByTitleArtist: [TitleArtistKey: [ObservedRow]] = [:]
        var artistRowCounts: [String: Int] = [:]
        var missingAlbumMilliseconds: Int64 = 0

        if let days = normalizedDays {
            let sortedDates = days.days.keys.sorted()
            for date in sortedDates {
                guard let rows = days.days[date] else { continue }
                for row in rows {
                    let titleDisplay = cachedDisplay(row.title)
                    let titleKey = cachedNormalized(titleDisplay)
                    let albumDisplay = cachedDisplay(row.album)
                    let albumKey = cachedNormalized(albumDisplay)
                    let artistDisplay = cachedDisplay(row.artist)
                    let artistKey = cachedNormalized(artistDisplay)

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

                    guard let albumDisplay, let albumKey else {
                        missingAlbumMilliseconds = SafeMath.saturatingAdd(missingAlbumMilliseconds, row.milliseconds)
                        continue
                    }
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
                        acc.untitledMilliseconds = SafeMath.saturatingAdd(acc.untitledMilliseconds, row.milliseconds)
                    }
                    builtAlbums[key] = acc
                    builtAlbumRows[key, default: []].append(ScopedAlbumRow(
                        date: date,
                        title: titleDisplay,
                        titleNormalized: titleKey,
                        milliseconds: row.milliseconds,
                        plays: row.plays,
                        skips: row.skips
                    ))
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

        let artistSongsAvailable = resolvedSongsStatus == .available
        let artistDaysAvailable = resolvedDaysStatus == .available
        let builtArtistBrowseEntries = known.sorted { $0.key < $1.key }.map { key, displayName in
            let records = artistSongsAvailable ? (byArtist[key] ?? []) : nil
            let playCount = records.map { records in
                records.reduce(0) { SafeMath.saturatingAdd($0, $1.totalPlays) }
            }
            let credited = dashboardAvailable
                ? (activityByKey[key]?.creditedMilliseconds ?? 0)
                : nil
            let albumCount = artistDaysAvailable ? (keysByArtist[key]?.count ?? 0) : nil
            return MusicArtistBrowseEntry(
                name: displayName,
                creditedMilliseconds: credited,
                playCount: playCount,
                songCount: records?.count,
                albumCount: albumCount
            )
        }

        self.knownArtists = known
        self.artistActivityByKey = activityByKey
        self.dashboardSpellingsByKey = spellings
        self.songsByID = byID
        self.songsByTitleArtist = byTitleArtist
        self.songsByTitle = byTitle
        self.songsByArtistKey = byArtist
        self.albums = builtAlbums
        self.albumRowsByKey = builtAlbumRows
        self.albumKeysByTitle = keysByTitle
        self.albumKeysByArtist = keysByArtist
        self.observedByTitle = observedRowsByTitle
        self.observedByTitleArtist = observedRowsByTitleArtist
        self.observedArtistRowCounts = artistRowCounts
        self.missingAlbumMilliseconds = missingAlbumMilliseconds
        self.precomputedArtistBrowseEntries = builtArtistBrowseEntries

        // Precompute browse rows and each album's representative song once so
        // repeated view/page lookups never redo sorting or song matching.
        var representatives: [AlbumKey: SongRecord] = [:]
        if songsStatus == .available {
            representatives.reserveCapacity(builtAlbums.count)
            for (key, acc) in builtAlbums {
                if let rep = representativeSong(for: acc) { representatives[key] = rep }
            }
        }
        self.representativeSongsByAlbum = representatives
        self.precomputedAlbumBrowseEntries = builtAlbums.map { key, acc in
            let rep = representatives[key]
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
            parts.append("Songs \(songsStatus.coverageWord)")
        }
        if daysStatus == .available {
            if let through = daysThroughISO {
                parts.append("Day detail through \(through)")
            } else {
                parts.append("Day detail available")
            }
        } else {
            parts.append("Day detail \(daysStatus.coverageWord)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Browse inventory

    /// Artist rows for `ArtistsBrowseView`. Each source contributes only its own
    /// fields and is `nil` when unavailable; sources are never added together.
    var artistBrowseEntries: [MusicArtistBrowseEntry] {
        precomputedArtistBrowseEntries
    }

    /// Observed album rows for `AlbumsBrowseView`. Each observed title +
    /// credited artist group stays distinct; editions and uncredited albums are
    /// never merged.
    var albumBrowseEntries: [MusicAlbumBrowseEntry] {
        precomputedAlbumBrowseEntries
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

    func page(
        for route: MusicRoute,
        scope: MusicDetailScope = .allTime,
        store: DashboardStore? = nil
    ) -> MusicDetailPage {
        if scope.isAllTime {
            switch route {
            case .artist(let name):
                return resolveArtist(name)
            case .album(let title, let artist, let artistIsKnown):
                return resolveAlbum(title: title, artist: artist, artistIsKnown: artistIsKnown)
            case .song(let id, let title, let artist):
                return resolveSong(id: id, title: title, artist: artist)
            }
        }
        return scopedPage(for: route, scope: scope, store: store)
    }

    private func scopedPage(
        for route: MusicRoute,
        scope: MusicDetailScope,
        store: DashboardStore?
    ) -> MusicDetailPage {
        switch route {
        case .song(let id, let title, let artist):
            let base = resolveSong(id: id, title: title, artist: artist)
            guard case .song(let page) = base else { return base }
            var notes = page.notes
            let scopedRecord: SongRecord?
            if let record = page.record {
                if scope.supportsMonthlySongCounts {
                    let months = record.months.filter { scope.includesMonth($0.month) }
                    if months.isEmpty {
                        scopedRecord = nil
                        notes.append("No Daily Tracks plays recorded in \(scope.label).")
                    } else {
                        scopedRecord = record.replacingMonths(months)
                    }
                } else {
                    scopedRecord = nil
                    notes.append("Song play totals are available for All Time, years, and months.")
                }
            } else {
                scopedRecord = nil
            }
            let scopedObservedResult = observedSongForSongPage(
                record: page.record,
                title: page.title,
                artist: page.artist,
                scope: scope
            )
            if scopedObservedResult.ambiguous && !notes.contains(Self.ambiguousObservedNote) {
                notes.append(Self.ambiguousObservedNote)
            }
            let scopedObserved = scopedObservedResult.observed
            return .song(MusicSongPage(
                title: page.title,
                artist: page.artist,
                artistRoute: page.artistRoute,
                record: scopedRecord,
                route: page.route,
                songsStatus: page.songsStatus,
                daysStatus: page.daysStatus,
                observed: scopedObserved,
                notes: notes
            ))

        case .artist(let name):
            let base = resolveArtist(name)
            guard case .artist(let page) = base else { return base }
            guard let key = MusicIdentity.normalized(page.name) else { return base }

            let scopedActivity: MusicArtistPlayActivity?
            if let store, dashboardStatus == .available, let dayRange = scope.dayNumberRange(clampedTo: store) {
                scopedActivity = Self.artistActivity(for: key, in: dayRange, store: store)
            } else {
                scopedActivity = nil
            }

            var notes: [String] = []
            let scopedSongs: [MusicSongLink]
            if songsStatus == .available {
                if scope.supportsMonthlySongCounts {
                    scopedSongs = (songsByArtistKey[key] ?? []).compactMap { record -> MusicSongLink? in
                        let months = record.months.filter { scope.includesMonth($0.month) }
                        guard !months.isEmpty else { return nil }
                        let scoped = record.replacingMonths(months)
                        guard scoped.totalPlays > 0 || scoped.totalMilliseconds > 0 else { return nil }
                        return MusicSongLink(
                            id: scoped.id,
                            title: scoped.title,
                            artist: scoped.displayArtist,
                            totalPlays: scoped.totalPlays,
                            totalSkips: scoped.totalSkips,
                            totalMilliseconds: scoped.totalMilliseconds,
                            route: .songLink(scoped)
                        )
                    }.sorted {
                        if $0.totalPlays != $1.totalPlays { return $0.totalPlays > $1.totalPlays }
                        if $0.totalMilliseconds != $1.totalMilliseconds { return $0.totalMilliseconds > $1.totalMilliseconds }
                        return $0.title < $1.title
                    }
                } else {
                    scopedSongs = []
                    notes.append("Song counts are available for All Time, years, and months.")
                }
            } else {
                scopedSongs = []
                notes.append("Daily Tracks songs are unavailable: \(songsStatus.description(for: "Songs data"))")
            }

            let scopedAlbums: [MusicAlbumLink] = (albumKeysByArtist[key] ?? []).compactMap { albumKey -> MusicAlbumLink? in
                guard let acc = albums[albumKey] else { return nil }
                let rows = (albumRowsByKey[albumKey] ?? []).filter { scope.includesDate($0.date) }
                guard !rows.isEmpty else { return nil }
                var ms: Int64 = 0
                var dates = Set<String>()
                var titles = Set<String>()
                for row in rows {
                    ms = SafeMath.saturatingAdd(ms, row.milliseconds)
                    dates.insert(row.date)
                    if let tk = row.titleNormalized { titles.insert(tk) }
                }
                let rep = representativeSongsByAlbum[albumKey]
                return MusicAlbumLink(
                    title: acc.titleDisplay,
                    artist: acc.artistDisplay,
                    observedMilliseconds: ms,
                    observedDayCount: dates.count,
                    trackCount: titles.count,
                    route: .album(title: acc.titleDisplay, artist: acc.artistDisplay, artistIsKnown: true),
                    representativeSongID: rep?.id,
                    representativeSongTitle: rep?.title
                )
            }.sorted {
                if $0.observedMilliseconds != $1.observedMilliseconds { return $0.observedMilliseconds > $1.observedMilliseconds }
                return $0.title < $1.title
            }

            return .artist(MusicArtistPage(
                name: page.name,
                route: page.route,
                playActivity: scopedActivity,
                songs: scopedSongs,
                albums: scopedAlbums,
                dashboardStatus: page.dashboardStatus,
                songsStatus: page.songsStatus,
                daysStatus: page.daysStatus,
                notes: notes
            ))

        case .album(let title, let artist, let artistIsKnown):
            let base = resolveAlbum(title: title, artist: artist, artistIsKnown: artistIsKnown)
            guard case .album(let page) = base else { return base }
            guard let titleKey = MusicIdentity.normalized(page.title) else { return base }
            let artistKey = MusicIdentity.normalized(page.artist)
            let key = AlbumKey(title: titleKey, artist: artistKey)
            let rows = (albumRowsByKey[key] ?? []).filter { scope.includesDate($0.date) }
            var ms: Int64 = 0
            var dates = Set<String>()
            var untitledCount = 0
            var untitledMs: Int64 = 0
            var playSum = 0, playMatched = 0
            var skipSum = 0, skipMatched = 0
            var tracksByKey: [String: TrackAccumulator] = [:]
            for row in rows {
                ms = SafeMath.saturatingAdd(ms, row.milliseconds)
                dates.insert(row.date)
                if let p = row.plays { playSum = SafeMath.saturatingAdd(playSum, p); playMatched += 1 }
                if let s = row.skips { skipSum = SafeMath.saturatingAdd(skipSum, s); skipMatched += 1 }
                if let t = row.title, let tk = row.titleNormalized {
                    var track = tracksByKey[tk] ?? TrackAccumulator(titleDisplay: t)
                    track.milliseconds = SafeMath.saturatingAdd(track.milliseconds, row.milliseconds)
                    track.dates.insert(row.date)
                    track.rowCount += 1
                    if let p = row.plays { track.playSum = SafeMath.saturatingAdd(track.playSum, p); track.playMatched += 1 }
                    if let s = row.skips { track.skipSum = SafeMath.saturatingAdd(track.skipSum, s); track.skipMatched += 1 }
                    tracksByKey[tk] = track
                } else {
                    untitledCount += 1
                    untitledMs = SafeMath.saturatingAdd(untitledMs, row.milliseconds)
                }
            }
            let tracks = tracksByKey.values.map { track -> MusicAlbumTrack in
                let sortedDates = track.dates.sorted()
                return MusicAlbumTrack(
                    title: track.titleDisplay,
                    observedMilliseconds: track.milliseconds,
                    observedDayCount: track.dates.count,
                    firstObservedDate: sortedDates.first ?? "",
                    lastObservedDate: sortedDates.last ?? "",
                    plays: Self.coverage(sum: track.playSum, matched: track.playMatched, total: track.rowCount),
                    skips: Self.coverage(sum: track.skipSum, matched: track.skipMatched, total: track.rowCount),
                    songResolution: trackResolution(title: track.titleDisplay, artist: page.artist)
                )
            }.sorted {
                if $0.observedMilliseconds != $1.observedMilliseconds { return $0.observedMilliseconds > $1.observedMilliseconds }
                return $0.title < $1.title
            }
            let sortedDates = dates.sorted()
            var notes = page.notes
            if rows.isEmpty {
                notes.insert("No listening recorded for this album in \(scope.label).", at: 0)
            }
            return .album(MusicAlbumPage(
                title: page.title,
                artist: page.artist,
                artistRoute: page.artistRoute,
                observedMilliseconds: ms,
                observedDayCount: dates.count,
                firstObservedDate: sortedDates.first ?? "",
                lastObservedDate: sortedDates.last ?? "",
                rowCount: rows.count,
                untitledRowCount: untitledCount,
                untitledMilliseconds: untitledMs,
                plays: Self.coverage(sum: playSum, matched: playMatched, total: rows.count),
                skips: Self.coverage(sum: skipSum, matched: skipMatched, total: rows.count),
                tracks: tracks,
                route: page.route,
                songsStatus: page.songsStatus,
                daysStatus: page.daysStatus,
                notes: notes
            ))
        }
    }

    private static func artistActivity(
        for artistKey: String,
        in dayRange: ClosedRange<Int>,
        store: DashboardStore
    ) -> MusicArtistPlayActivity? {
        var matchingArtistIndices = Set<Int>()
        for idx in store.artistNames.indices where !store.artistIsUnknown[idx] {
            if MusicIdentity.normalized(store.artistNames[idx]) == artistKey {
                matchingArtistIndices.insert(idx)
            }
        }
        guard !matchingArtistIndices.isEmpty else { return nil }
        var totalMs: Int64 = 0
        var activeDays = Set<Int>()
        var genreMs: [Int: Int64] = [:]
        var unknownGenre = false
        for entry in store.entries(inDays: dayRange) where matchingArtistIndices.contains(entry.artistIndex) {
            totalMs = SafeMath.saturatingAdd(totalMs, entry.milliseconds)
            activeDays.insert(entry.daysAgo)
            let g = entry.genreIndex
            if store.genreNames.indices.contains(g) && !store.genreIsUnknown[g] {
                genreMs[g] = SafeMath.saturatingAdd(genreMs[g] ?? 0, entry.milliseconds)
            } else {
                unknownGenre = true
            }
        }
        guard !activeDays.isEmpty else { return nil }
        let sortedDays = activeDays.sorted()
        let first = sortedDays.last.map { CivilDate.fromDayNumber(store.endDayNumber - $0).isoString }
        let last = sortedDays.first.map { CivilDate.fromDayNumber(store.endDayNumber - $0).isoString }
        let genres = genreMs.compactMap { genreIdx, ms -> MusicGenreCredit? in
            guard genreIdx >= 0, genreIdx < store.genreNames.count else { return nil }
            return MusicGenreCredit(
                name: store.genreNames[genreIdx],
                milliseconds: ms,
                share: totalMs > 0 ? Double(ms) / Double(totalMs) : 0
            )
        }.sorted {
            if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
            return $0.name < $1.name
        }
        return MusicArtistPlayActivity(
            creditedMilliseconds: totalMs,
            activeDayCount: activeDays.count,
            firstDayISO: first,
            lastDayISO: last,
            topGenres: genres,
            hasUnknownGenreTime: unknownGenre
        )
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
                ? "Artist details are unavailable because listening.duckdb could not be read."
                : "No recorded artist in listening.duckdb matches \"\(displayName)\"."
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
            notes.append("Play Activity is unavailable: listening.duckdb could not be loaded.")
        } else if activity == nil {
            notes.append("No credited Play Activity rows match this artist in listening.duckdb.")
        }
        if songsStatus != .available {
            notes.append("Daily Tracks songs are unavailable: \(songsStatus.description(for: "Songs data"))")
        }
        if daysStatus != .available {
            notes.append("Observed albums are unavailable: \(daysStatus.description(for: "Day detail"))")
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
                message: "Album detail requires day-detail rows in listening.duckdb. \(daysStatus.description(for: "Day detail"))",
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
                    message: "No observed album named \"\(titleDisplay)\" appears in listening.duckdb.",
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
                message = "No observed day-detail rows in listening.duckdb match album \"\(titleDisplay)\" credited to \"\(artistDisplay)\"."
            } else {
                message = "No observed day-detail rows in listening.duckdb match an album named \"\(titleDisplay)\" with no credited artist."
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
        let rep = representativeSongsByAlbum[key]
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
            notes.append("Song links are unavailable: \(songsStatus.description(for: "Songs data"))")
        }
        if acc.untitledRowCount > 0 {
            let noun = acc.untitledRowCount == 1 ? "row" : "rows"
            notes.append("\(acc.untitledRowCount) \(noun) in this album have no title; they are included in observed time and counters but are not listed as tracks.")
        }
        if plays.state != .complete || skips.state != .complete {
            notes.append("Some day-detail rows lack Daily Tracks play counters; missing counters are shown as not covered, never as zero.")
        }
        notes.append("Observed albums group day-detail rows from listening.duckdb by album title and credited artist. Compilations can split across credited artists, and editions with the same title and credited artist can merge.")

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
            untitledMilliseconds: acc.untitledMilliseconds,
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
            var notes: [String] = []
            if trimmedID != record.id {
                notes.append("Song ID \"\(trimmedID)\" resolves to its confirmed recording group represented by ID \"\(record.id)\".")
            }
            return .song(makeSongPage(record: record, routeNotes: notes))
        }

        if let titleDisplay {
            if songsStatus == .available {
                switch songMatches(titleDisplay: titleDisplay, artist: artistDisplay) {
                case .one(let record):
                    var notes: [String] = []
                    if let trimmedID, songsByID[trimmedID] == nil {
                        let basis = artistDisplay == nil ? "unique title" : "title and artist"
                        notes.append("Song ID \"\(trimmedID)\" is not in listening.duckdb songs; this page matched by \(basis).")
                    }
                    return .song(makeSongPage(record: record, routeNotes: notes))
                case .many(let records):
                    return .songChoices(
                        title: titleDisplay,
                        artist: artistDisplay,
                        candidates: records.map(Self.songCandidate)
                    )
                case .none:
                    if let partial = partialSongPage(title: titleDisplay, artist: artistDisplay, idNote: trimmedID.map { "Song ID \"\($0)\" is not in listening.duckdb songs." }) {
                        return partial
                    }
                    let suffix = artistDisplay.map { " by \($0)" } ?? ""
                    let idPrefix = trimmedID.map { "Song ID \"\($0)\" was not found. " } ?? ""
                    return .unavailable(MusicUnavailablePage(
                        kind: .song,
                        query: titleDisplay,
                        reason: .notFound,
                        title: "Song not found",
                        message: "\(idPrefix)No song in listening.duckdb songs matches \"\(titleDisplay)\"\(suffix) and no day-detail rows match it.",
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
                    message: "\(songsStatus.description(for: "Songs data")) No day-detail rows match \"\(titleDisplay)\"\(suffix) either.",
                    notes: [daysStatus.description(for: "Day detail")]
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
                    message: "No song in listening.duckdb songs has ID \"\(trimmedID)\".",
                    notes: []
                ))
            }
            return .unavailable(MusicUnavailablePage(
                kind: .song,
                query: trimmedID,
                reason: .sourcesUnavailable,
                title: "Song unavailable",
                message: "Song ID \"\(trimmedID)\" cannot be resolved because \(songsStatus.description(for: "Songs data"))",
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
            let result = observedSongForSongPage(record: record, title: record.title, artist: artistDisplay)
            observed = result.observed
            if result.ambiguous {
                notes.append(Self.ambiguousObservedNote)
            } else if observed != nil {
                notes.append("Observed day-detail rows are shown separately and are not added to Daily Tracks totals.")
            }
        } else {
            notes.append("Observed day-detail rows are unavailable: \(daysStatus.description(for: "Day detail"))")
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
                message: "Multiple day-detail rows share the title \"\(title)\" with different artist credits, and listening.duckdb songs do not provide a matching song to disambiguate them.",
                notes: [daysStatus.description(for: "Day detail")]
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
        notes.append("This song is not in listening.duckdb songs; showing observed day-detail rows only.")
        notes.append("Observed day-detail rows are not added to Daily Tracks totals.")
        if songsStatus != .available {
            notes.append(songsStatus.description(for: "Songs data"))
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

    private static let ambiguousObservedNote = "Observed day-detail rows match multiple song IDs and are not attributed to this candidate."

    private func observedSongForSongPage(
        record: SongRecord?,
        title: String,
        artist: String?,
        scope: MusicDetailScope? = nil
    ) -> (observed: MusicObservedSong?, ambiguous: Bool) {
        guard daysStatus == .available else { return (nil, false) }
        if let record, hasAmbiguousSongMatch(record) {
            return (nil, true)
        }
        let constraint: ObservedArtistConstraint
        if let artistDisplay = artist, let artistKey = MusicIdentity.normalized(artistDisplay) {
            constraint = .exact(artistKey)
        } else if record != nil {
            constraint = .uncredited
        } else {
            constraint = .any
        }
        var rows = observedRows(title: title, constraint: constraint)
        if let scope {
            rows = rows.filter { scope.includesDate($0.date) }
        }
        return (makeObservedSong(rows: rows), false)
    }

    /// Independent song IDs that share the same title + credited artist cannot
    /// claim day-detail rows without track IDs; never attribute those rows to
    /// one arbitrary candidate.
    private func hasAmbiguousSongMatch(_ record: SongRecord) -> Bool {
        switch songMatches(
            titleDisplay: record.title,
            artist: record.displayArtist,
            uncreditedOnly: record.displayArtist == nil
        ) {
        case .many:
            return true
        case .one, .none:
            return false
        }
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
        var dailyTime: [String: Int64] = [:]
        var playSum = 0, playMatched = 0
        var skipSum = 0, skipMatched = 0
        var missingAlbumRows = 0
        var missingAlbumMilliseconds: Int64 = 0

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
            dailyTime[row.date] = SafeMath.saturatingAdd(dailyTime[row.date] ?? 0, row.milliseconds)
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
                missingAlbumMilliseconds = SafeMath.saturatingAdd(missingAlbumMilliseconds, row.milliseconds)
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

        let dates = dailyTime.keys.sorted(by: >)
        return MusicObservedSong(
            observedMilliseconds: total,
            observedDayCount: dates.count,
            firstObservationDate: dates.last,
            lastObservationDate: dates.first,
            observationDates: dates,
            dailyTime: dailyTime,
            plays: Self.coverage(sum: playSum, matched: playMatched, total: rows.count),
            skips: Self.coverage(sum: skipSum, matched: skipMatched, total: rows.count),
            albums: albumLinks,
            rowsWithMissingAlbum: missingAlbumRows,
            missingAlbumMilliseconds: missingAlbumMilliseconds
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
            albumTitle: record.albumTitle,
            durationMS: record.durationMS,
            catalogID: record.catalogID,
            memberIDs: record.memberIDs.isEmpty ? [record.id] : record.memberIDs,
            totalPlays: record.totalPlays,
            totalSkips: record.totalSkips,
            totalMilliseconds: record.totalMilliseconds
        )
    }

    private func sourceStatusNotes() -> [String] {
        var notes: [String] = []
        if dashboardStatus != .available { notes.append("Play Activity could not be loaded from listening.duckdb.") }
        if songsStatus != .available { notes.append(songsStatus.description(for: "Songs data")) }
        if daysStatus != .available { notes.append(daysStatus.description(for: "Day detail")) }
        return notes
    }
}
