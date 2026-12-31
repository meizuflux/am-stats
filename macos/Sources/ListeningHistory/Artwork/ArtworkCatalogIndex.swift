import DuckDB
import Foundation

/// Resolves ranking display names to accepted Apple Music / purchased /
/// service-matched catalog IDs from v2 `v_artwork_catalog_ids` without doing
/// file I/O on the main actor. Missing, invalid, or unrelated sources resolve to `nil`.
struct ArtworkCatalogIndex: Sendable {
    struct PairKey: Hashable, Sendable {
        let title: String
        let artist: String
    }

    private let byArtist: [String: SongRecord]
    private let byPair: [PairKey: SongRecord]
    private let songsByArtist: [String: [SongRecord]]
    private let songsByPair: [PairKey: [SongRecord]]
    private let uniqueByTitle: [String: SongRecord]
    private let catalogIDsByPair: [PairKey: [String]]
    private let catalogIDsByArtist: [String: [String]]
    private let uniqueCatalogIDsByTitle: [String: [String]]
    private let fallbackIDsByPair: [PairKey: String]
    private let fallbackIDsByArtist: [String: [String]]

    /// Loads and caches the songs index off the main actor from `listening.duckdb`.
    static func load(beside path: String?) async -> ArtworkCatalogIndex? {
        guard let database = ListeningDatabaseLocation.url(beside: path) else { return nil }
        return await ArtworkCatalogDatabaseCache.shared.load(database)
    }

    init(songs: [SongRecord], fallbackIDsByPair: [String: String] = [:]) {
        var artistLists: [String: [SongRecord]] = [:]
        var pairLists: [PairKey: [SongRecord]] = [:]
        var titles: [String: [SongRecord]] = [:]
        for song in songs {
            let titleKey = Self.normalized(song.title)
            let artistKey = Self.normalized(song.artist)
            if let artistKey {
                artistLists[artistKey, default: []].append(song)
            }
            if let titleKey, let artistKey {
                pairLists[PairKey(title: titleKey, artist: artistKey), default: []].append(song)
            }
            if let titleKey {
                titles[titleKey, default: []].append(song)
            }
        }
        let artists = artistLists.mapValues { $0.sorted { Self.isPreferred($0, over: $1) } }
        let pairs = pairLists.mapValues { $0.sorted { Self.isPreferred($0, over: $1) } }
        var unique: [String: SongRecord] = [:]
        for (key, matches) in titles where matches.count == 1 {
            unique[key] = matches[0]
        }
        var parsedFallback: [PairKey: String] = [:]
        for raw in fallbackIDsByPair.keys.sorted() {
            guard let id = fallbackIDsByPair[raw] else { continue }
            let parts = raw.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            parsedFallback[PairKey(title: String(parts[0]), artist: String(parts[1]))] = id
        }
        self.init(
            songsByArtist: artists,
            songsByPair: pairs,
            uniqueByTitle: unique,
            catalogIDsByPair: [:],
            catalogIDsByArtist: [:],
            uniqueCatalogIDsByTitle: [:],
            fallbackIDsByPair: parsedFallback
        )
    }

    init(
        v2Entries: [(title: String?, artist: String?, albumTitle: String?, externalID: String, songKey: String)],
        fallbackIDsByPair: [PairKey: String] = [:]
    ) {
        var artistLists: [String: [SongRecord]] = [:]
        var pairLists: [PairKey: [SongRecord]] = [:]
        var titleSongs: [String: [SongRecord]] = [:]
        var titleSongKeys: [String: Set<String>] = [:]
        var pairIDs: [PairKey: [String]] = [:]
        var pairIDSeen: [PairKey: Set<String>] = [:]
        var artistIDs: [String: [String]] = [:]
        var artistIDSeen: [String: Set<String>] = [:]
        var titleIDs: [String: [String]] = [:]
        var titleIDSeen: [String: Set<String>] = [:]
        var seenRecordKeysByArtist: [String: Set<String>] = [:]
        var seenRecordKeysByPair: [PairKey: Set<String>] = [:]

        for entry in v2Entries {
            let titleKey = Self.normalized(entry.title)
            let artistKey = Self.normalized(entry.artist)
            let extID = entry.externalID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !extID.isEmpty else { continue }

            let record = SongRecord(
                id: entry.songKey,
                title: entry.title ?? extID,
                artist: entry.artist,
                months: [],
                albumTitle: entry.albumTitle,
                catalogID: extID
            )
            if let artistKey {
                if artistIDSeen[artistKey, default: []].insert(extID).inserted {
                    artistIDs[artistKey, default: []].append(extID)
                }
                if seenRecordKeysByArtist[artistKey, default: []].insert(entry.songKey).inserted {
                    artistLists[artistKey, default: []].append(record)
                }
            }
            if let titleKey, let artistKey {
                let pair = PairKey(title: titleKey, artist: artistKey)
                if pairIDSeen[pair, default: []].insert(extID).inserted {
                    pairIDs[pair, default: []].append(extID)
                }
                if seenRecordKeysByPair[pair, default: []].insert(entry.songKey).inserted {
                    pairLists[pair, default: []].append(record)
                }
            }
            if let titleKey {
                titleSongKeys[titleKey, default: []].insert(entry.songKey)
                titleSongs[titleKey, default: []].append(record)
                if titleIDSeen[titleKey, default: []].insert(extID).inserted {
                    titleIDs[titleKey, default: []].append(extID)
                }
            }
        }
        var unique: [String: SongRecord] = [:]
        var uniqueIDs: [String: [String]] = [:]
        for (key, keys) in titleSongKeys where keys.count == 1 {
            if let first = titleSongs[key]?.first {
                unique[key] = first
            }
            if let ids = titleIDs[key] {
                uniqueIDs[key] = ids
            }
        }
        self.init(
            songsByArtist: artistLists,
            songsByPair: pairLists,
            uniqueByTitle: unique,
            catalogIDsByPair: pairIDs,
            catalogIDsByArtist: artistIDs,
            uniqueCatalogIDsByTitle: uniqueIDs,
            fallbackIDsByPair: fallbackIDsByPair
        )
    }

    private init(
        songsByArtist: [String: [SongRecord]],
        songsByPair: [PairKey: [SongRecord]],
        uniqueByTitle: [String: SongRecord],
        catalogIDsByPair: [PairKey: [String]],
        catalogIDsByArtist: [String: [String]],
        uniqueCatalogIDsByTitle: [String: [String]],
        fallbackIDsByPair: [PairKey: String]
    ) {
        self.songsByArtist = songsByArtist
        self.songsByPair = songsByPair
        self.byArtist = songsByArtist.compactMapValues(\.first)
        self.byPair = songsByPair.compactMapValues(\.first)
        self.uniqueByTitle = uniqueByTitle
        self.catalogIDsByPair = catalogIDsByPair
        self.catalogIDsByArtist = catalogIDsByArtist
        self.uniqueCatalogIDsByTitle = uniqueCatalogIDsByTitle
        self.fallbackIDsByPair = fallbackIDsByPair
        var fallbackByArtist: [String: [String]] = [:]
        for pair in fallbackIDsByPair.keys.sorted(by: {
            $0.artist == $1.artist ? $0.title < $1.title : $0.artist < $1.artist
        }) {
            guard let id = fallbackIDsByPair[pair] else { continue }
            fallbackByArtist[pair.artist, default: []].append(id)
        }
        self.fallbackIDsByArtist = fallbackByArtist
    }

    /// Resolves a numeric catalog ID using the loaded songs catalog first,
    /// then falling back to locally cached iTunes lookup metadata for Play
    /// Activity-only songs.
    func resolveCatalogID(title: String?, artist: String?) -> String? {
        resolveCatalogIDs(title: title, artist: artist).first
    }

    /// Ordered catalog-ID candidates for artwork lookup. Exact song matches win;
    /// when a song lookup misses, other songs by the same artist (or cached
    /// iTunes fallbacks) are tried so one stale catalog ID does not hide a cover.
    func resolveCatalogIDs(title: String?, artist: String?) -> [String] {
        let titleKey = Self.normalized(title)
        let artistKey = Self.normalized(artist)
        var ids: [String] = []
        var seen = Set<String>()
        func append(_ raw: String?) {
            guard let raw, !raw.isEmpty, seen.insert(raw).inserted else { return }
            ids.append(raw)
        }
        func appendRecord(_ record: SongRecord) {
            if !record.id.hasPrefix("recording:") && !record.id.hasPrefix("track:") {
                append(record.id)
            }
            append(record.catalogID)
        }
        switch (titleKey, artistKey) {
        case let (title?, artist?):
            let pair = PairKey(title: title, artist: artist)
            for id in catalogIDsByPair[pair] ?? [] { append(id) }
            for record in songsByPair[pair] ?? [] {
                appendRecord(record)
            }
            if let fallback = fallbackIDsByPair[pair] {
                append(fallback)
            }
        case let (nil, artist?):
            for id in catalogIDsByArtist[artist] ?? [] { append(id) }
            for record in songsByArtist[artist] ?? [] {
                appendRecord(record)
            }
            for fallback in fallbackIDsByArtist[artist] ?? [] {
                append(fallback)
            }
        case let (title?, nil):
            for id in uniqueCatalogIDsByTitle[title] ?? [] { append(id) }
            if let record = uniqueByTitle[title] {
                appendRecord(record)
            }
        case (nil, nil):
            break
        }
        return ids
    }

    static func itunesCacheURL(beside songsURL: URL) -> URL? {
        let dir = songsURL.deletingLastPathComponent()
        let candidates = [
            dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("itunes-lookup/cache.json"),
            dir.appendingPathComponent("itunes-lookup/cache.json")
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func loadITunesCacheFallbackIDs(beside songsURL: URL) -> [PairKey: String] {
        guard let cacheURL = itunesCacheURL(beside: songsURL),
              let data = try? Data(contentsOf: cacheURL, options: [.mappedIfSafe]),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["entries"] as? [String: Any] else {
            return [:]
        }
        var result: [PairKey: String] = [:]
        for value in entries.values {
            guard let entry = value as? [String: Any],
                  (entry["status"] as? String) == "ok",
                  let rawID = entry["catalogId"] as? String,
                  let catalogID = AppleArtworkFetcher.validatedCatalogID(rawID),
                  let attrs = entry["attributes"] as? [String: Any],
                  let titleKey = normalized(attrs["trackName"] as? String),
                  let artistKey = normalized(attrs["artistName"] as? String) else {
                continue
            }
            let key = PairKey(title: titleKey, artist: artistKey)
            if result[key] == nil {
                result[key] = catalogID
            }
        }
        return result
    }

    func resolve(title: String?, artist: String?) -> SongRecord? {
        let titleKey = Self.normalized(title)
        let artistKey = Self.normalized(artist)
        switch (titleKey, artistKey) {
        case let (title?, artist?):
            return byPair[PairKey(title: title, artist: artist)]
        case let (nil, artist?):
            return byArtist[artist]
        case let (title?, nil):
            return uniqueByTitle[title]
        case (nil, nil):
            return nil
        }
    }

    private static func normalized(_ value: String?) -> String? {
        MusicIdentity.normalized(value)
    }

    private static func isPreferred(_ lhs: SongRecord, over rhs: SongRecord) -> Bool {
        if lhs.totalPlays != rhs.totalPlays { return lhs.totalPlays > rhs.totalPlays }
        if lhs.totalMilliseconds != rhs.totalMilliseconds { return lhs.totalMilliseconds > rhs.totalMilliseconds }
        let left = SongRecord.titleOrder(lhs, rhs)
        let right = SongRecord.titleOrder(rhs, lhs)
        if left != right { return left }
        return lhs.id < rhs.id
    }
}

private actor ArtworkCatalogDatabaseCache {
    private struct CacheKey: Equatable, Hashable, Sendable {
        let database: HandoffFileStamp
        let itunesCache: HandoffFileStamp?

        func hash(into hasher: inout Hasher) {
            hasher.combine(database.path)
            hasher.combine(database.modifiedAt)
            hasher.combine(database.fileSize)
            hasher.combine(database.fileNumber)
            hasher.combine(itunesCache?.path)
            hasher.combine(itunesCache?.modifiedAt)
            hasher.combine(itunesCache?.fileSize)
            hasher.combine(itunesCache?.fileNumber)
        }
    }

    private struct InFlightLoad {
        let token: UInt64
        let task: Task<ArtworkCatalogIndex?, Never>
    }

    static let shared = ArtworkCatalogDatabaseCache()

    private var stamp: CacheKey?
    private var value: ArtworkCatalogIndex?
    private var inFlight: [CacheKey: InFlightLoad] = [:]
    private var nextInFlightToken: UInt64 = 0

    private func makeKey(database: URL) -> CacheKey? {
        guard let databaseStamp = HandoffFileStamp(fileURL: database) else { return nil }
        let cacheStamp = ArtworkCatalogIndex.itunesCacheURL(beside: database)
            .flatMap { HandoffFileStamp(fileURL: $0) }
        return CacheKey(database: databaseStamp, itunesCache: cacheStamp)
    }

    static func loadFromDatabase(_ databaseURL: URL) -> ArtworkCatalogIndex? {
        guard let db = try? ListeningDatabase.readOnlyDatabase(at: databaseURL),
              let connection = try? db.connect() else { return nil }
        guard let versionRes = try? connection.query("SELECT schema_version FROM v_coverage_bounds LIMIT 1"),
              versionRes.rowCount == 1,
              versionRes[0].cast(to: String.self)[0] == "2" else {
            return nil
        }
        let sql = """
            SELECT
                coalesce(r.title, t.title, o.title) AS title,
                a.artist,
                a.album_title,
                a.external_id,
                CASE WHEN a.recording_id IS NOT NULL THEN 'recording:' || CAST(a.recording_id AS VARCHAR)
                     ELSE 'track:' || CAST(a.track_id AS VARCHAR) END AS song_key
            FROM v_artwork_catalog_ids a
            JOIN tracks t ON t.track_id = a.track_id
            JOIN observations o ON o.row_id = t.source_row
            LEFT JOIN recordings r ON r.recording_id = a.recording_id
            LEFT JOIN v_release_totals rt ON rt.track_id = a.track_id
            ORDER BY coalesce(rt.plays, 0) DESC,
                     coalesce(rt.activity_ms, 0) DESC,
                     CASE a.namespace
                         WHEN 'apple_music' THEN 0
                         WHEN 'purchased' THEN 1
                         WHEN 'service_matched' THEN 2
                         ELSE 3 END ASC,
                     a.track_id ASC,
                     a.external_id ASC
            """
        guard let result = try? connection.query(sql) else { return nil }
        let titles = result[0].cast(to: String.self)
        let artists = result[1].cast(to: String.self)
        let albums = result[2].cast(to: String.self)
        let externalIDs = result[3].cast(to: String.self)
        let songKeys = result[4].cast(to: String.self)
        var entries: [(title: String?, artist: String?, albumTitle: String?, externalID: String, songKey: String)] = []
        entries.reserveCapacity(Int(result.rowCount))
        for index in 0..<result.rowCount {
            let i = DBInt(index)
            guard let extID = externalIDs[i], let songKey = songKeys[i] else { continue }
            entries.append((
                title: titles[i],
                artist: artists[i],
                albumTitle: albums[i],
                externalID: extID,
                songKey: songKey
            ))
        }
        let fallback = ArtworkCatalogIndex.loadITunesCacheFallbackIDs(beside: databaseURL)
        return ArtworkCatalogIndex(v2Entries: entries, fallbackIDsByPair: fallback)
    }

    func load(_ database: URL) async -> ArtworkCatalogIndex? {
        guard let current = makeKey(database: database) else {
            stamp = nil
            value = nil
            return nil
        }
        if current == stamp, let value { return value }
        if stamp != current {
            stamp = nil
            value = nil
        }

        // Coalesce concurrent loads for the same stamp onto one detached scan.
        // The in-flight task is stored before any await, so a second caller
        // entering the actor while the scan runs joins it instead of spawning
        // a duplicate scan (mirrors DayDetailLoadCache).
        if let existing = inFlight[current] {
            let loaded = await existing.task.value
            return finishLoad(loaded, currentKey: current, database: database)
        }

        nextInFlightToken &+= 1
        let token = nextInFlightToken
        let task = Task.detached(priority: .utility) { () -> ArtworkCatalogIndex? in
            Self.loadFromDatabase(database)
        }
        inFlight[current] = InFlightLoad(token: token, task: task)
        let loaded = await task.value
        if inFlight[current]?.token == token {
            inFlight.removeValue(forKey: current)
        }
        return finishLoad(loaded, currentKey: current, database: database)
    }

    private func finishLoad(_ loaded: ArtworkCatalogIndex?, currentKey: CacheKey, database: URL) -> ArtworkCatalogIndex? {
        guard let loaded, let after = makeKey(database: database), after == currentKey else {
            return loaded
        }
        stamp = currentKey
        value = loaded
        return loaded
    }
}
