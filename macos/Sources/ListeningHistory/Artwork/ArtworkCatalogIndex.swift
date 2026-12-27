import Foundation

/// Resolves ranking display names to song records from `listening.duckdb` (or a
/// legacy sibling `songs.json` fixture) so rows can pick a representative song
/// cover without doing file I/O on the main actor. Missing, invalid, or
/// unrelated sources resolve to `nil`.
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
    private let fallbackIDsByPair: [PairKey: String]
    private let fallbackIDsByArtist: [String: [String]]

    /// Loads and caches the songs index off the main actor for a database or
    /// legacy dashboard fixture path. Database snapshots read the persisted
    /// songs catalog through the cached read-only handle; standalone fixtures
    /// without a database keep the isolated sibling `songs.json` path.
    static func load(beside path: String?) async -> ArtworkCatalogIndex? {
        guard let path, !path.isEmpty else { return nil }
        if let database = ListeningDatabaseLocation.url(beside: path) {
            return await ArtworkCatalogDatabaseCache.shared.load(database)
        }
        guard let fileURL = SongsArchive.siblingURL(beside: path) else { return nil }
        return await ArtworkCatalogIndexCache.shared.load(fileURL: fileURL)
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
            fallbackIDsByPair: parsedFallback
        )
    }

    private init(
        songsByArtist: [String: [SongRecord]],
        songsByPair: [PairKey: [SongRecord]],
        uniqueByTitle: [String: SongRecord],
        fallbackIDsByPair: [PairKey: String]
    ) {
        self.songsByArtist = songsByArtist
        self.songsByPair = songsByPair
        self.byArtist = songsByArtist.compactMapValues(\.first)
        self.byPair = songsByPair.compactMapValues(\.first)
        self.uniqueByTitle = uniqueByTitle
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
            append(record.id)
            append(record.catalogID)
        }
        switch (titleKey, artistKey) {
        case let (title?, artist?):
            let pair = PairKey(title: title, artist: artist)
            for record in songsByPair[pair] ?? [] {
                appendRecord(record)
            }
            if let fallback = fallbackIDsByPair[pair] {
                append(fallback)
            }
        case let (nil, artist?):
            for record in songsByArtist[artist] ?? [] {
                appendRecord(record)
            }
            for fallback in fallbackIDsByArtist[artist] ?? [] {
                append(fallback)
            }
        case let (title?, nil):
            if let record = uniqueByTitle[title] {
                appendRecord(record)
            }
        case (nil, nil):
            break
        }
        return ids
    }

    func withFallbackIDs(_ fallback: [PairKey: String]) -> ArtworkCatalogIndex {
        guard !fallback.isEmpty else { return self }
        var merged = fallbackIDsByPair
        for (k, v) in fallback where merged[k] == nil { merged[k] = v }
        return ArtworkCatalogIndex(
            songsByArtist: songsByArtist,
            songsByPair: songsByPair,
            uniqueByTitle: uniqueByTitle,
            fallbackIDsByPair: merged
        )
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

    /// Artist-only lookup chooses the most played song for that artist;
    /// title-only lookup succeeds only when the title uniquely identifies one
    /// song; with both fields, both must match exactly after normalization.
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

private enum ArtworkCatalogIndexCache {
    static let shared = FileStampedLoadCache<ArtworkCatalogIndex>()
}

private actor ArtworkCatalogDatabaseCache {
    private struct CacheKey: Equatable, Sendable {
        let database: HandoffFileStamp
        let itunesCache: HandoffFileStamp?
    }

    static let shared = ArtworkCatalogDatabaseCache()

    private var stamp: CacheKey?
    private var value: ArtworkCatalogIndex?

    private func makeKey(database: URL) -> CacheKey? {
        guard let databaseStamp = HandoffFileStamp(fileURL: database) else { return nil }
        let cacheStamp = ArtworkCatalogIndex.itunesCacheURL(beside: database)
            .flatMap { HandoffFileStamp(fileURL: $0) }
        return CacheKey(database: databaseStamp, itunesCache: cacheStamp)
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
        let loaded = await Task.detached(priority: .utility) { () -> ArtworkCatalogIndex? in
            guard let archive = try? SongsDatabaseReader.read(database) else { return nil }
            let fallback = ArtworkCatalogIndex.loadITunesCacheFallbackIDs(beside: database)
            return ArtworkCatalogIndex(songs: archive.songs).withFallbackIDs(fallback)
        }.value
        guard let loaded, let after = makeKey(database: database), after == current else {
            return loaded
        }
        stamp = current
        value = loaded
        return loaded
    }
}

extension FileStampedLoadCache where Value == ArtworkCatalogIndex {
    func load(fileURL: URL) async -> ArtworkCatalogIndex? {
        let outcome = await load(
            fileURL: fileURL,
            priority: .utility,
            stampChangePolicy: .discard
        ) { data, fileURL -> HandoffLoadOutcome<ArtworkCatalogIndex> in
            guard let archive = SongsArchive.decode(data) else { return .invalid }
            guard HandoffContract.throughCompatibleWithDashboard(archive.through, inDirectoryOf: fileURL) else {
                return .invalid
            }
            if Task.isCancelled { return .cancelled }
            let fallback = ArtworkCatalogIndex.loadITunesCacheFallbackIDs(beside: fileURL)
            let base = ArtworkCatalogIndex(songs: archive.songs)
            return .loaded(base.withFallbackIDs(fallback))
        }
        if case let .loaded(index) = outcome { return index }
        return nil
    }
}
