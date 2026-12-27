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
    private let uniqueByTitle: [String: SongRecord]
    private let fallbackIDsByPair: [PairKey: String]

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
        var artists: [String: SongRecord] = [:]
        var pairs: [PairKey: SongRecord] = [:]
        var titles: [String: [SongRecord]] = [:]
        for song in songs {
            let titleKey = Self.normalized(song.title)
            let artistKey = Self.normalized(song.artist)
            if let artistKey {
                if let existing = artists[artistKey] {
                    if Self.isPreferred(song, over: existing) { artists[artistKey] = song }
                } else {
                    artists[artistKey] = song
                }
            }
            if let titleKey, let artistKey {
                let pair = PairKey(title: titleKey, artist: artistKey)
                if let existing = pairs[pair] {
                    if Self.isPreferred(song, over: existing) { pairs[pair] = song }
                } else {
                    pairs[pair] = song
                }
            }
            if let titleKey {
                titles[titleKey, default: []].append(song)
            }
        }
        var unique: [String: SongRecord] = [:]
        for (key, matches) in titles where matches.count == 1 {
            unique[key] = matches[0]
        }
        var parsedFallback: [PairKey: String] = [:]
        for (raw, id) in fallbackIDsByPair {
            let parts = raw.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            parsedFallback[PairKey(title: String(parts[0]), artist: String(parts[1]))] = id
        }
        byArtist = artists
        byPair = pairs
        uniqueByTitle = unique
        self.fallbackIDsByPair = parsedFallback
    }

    private init(
        byArtist: [String: SongRecord],
        byPair: [PairKey: SongRecord],
        uniqueByTitle: [String: SongRecord],
        fallbackIDsByPair: [PairKey: String]
    ) {
        self.byArtist = byArtist
        self.byPair = byPair
        self.uniqueByTitle = uniqueByTitle
        self.fallbackIDsByPair = fallbackIDsByPair
    }

    /// Resolves a numeric catalog ID using the loaded songs catalog first,
    /// then falling back to locally cached iTunes lookup metadata for Play
    /// Activity-only songs.
    func resolveCatalogID(title: String?, artist: String?) -> String? {
        if let record = resolve(title: title, artist: artist) {
            return record.id
        }
        if let titleKey = Self.normalized(title), let artistKey = Self.normalized(artist) {
            return fallbackIDsByPair[PairKey(title: titleKey, artist: artistKey)]
        }
        return nil
    }

    func withFallbackIDs(_ fallback: [PairKey: String]) -> ArtworkCatalogIndex {
        guard !fallback.isEmpty else { return self }
        var merged = fallbackIDsByPair
        for (k, v) in fallback where merged[k] == nil { merged[k] = v }
        return ArtworkCatalogIndex(
            byArtist: byArtist,
            byPair: byPair,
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
        let left = SongsPresentation.titleOrder(lhs, rhs)
        let right = SongsPresentation.titleOrder(rhs, lhs)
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
