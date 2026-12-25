import Foundation

/// Resolves ranking display names to song records from the sibling `songs.json`
/// handoff so rows can pick a representative song cover without doing file I/O
/// on the main actor. Missing, invalid, or unrelated files resolve to `nil`.
struct ArtworkCatalogIndex: Sendable {
    struct PairKey: Hashable, Sendable {
        let title: String
        let artist: String
    }

    private let byArtist: [String: SongRecord]
    private let byPair: [PairKey: SongRecord]
    private let uniqueByTitle: [String: SongRecord]
    private let fallbackIDsByPair: [PairKey: String]

    /// Loads and caches the songs index off the main actor for a dashboard
    /// handoff path. Only a literal `dashboard.json` sibling resolves.
    static func load(beside path: String?) async -> ArtworkCatalogIndex? {
        guard let path, let fileURL = SongsArchive.siblingURL(beside: path) else { return nil }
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

    /// Resolves a numeric catalog ID using `songs.json` first, then falling
    /// back to locally cached iTunes lookup metadata for Play Activity-only songs.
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

    static func loadITunesCacheFallbackIDs(beside songsURL: URL) -> [PairKey: String] {
        let dir = songsURL.deletingLastPathComponent()
        let candidates = [
            dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("itunes-lookup/cache.json"),
            dir.appendingPathComponent("itunes-lookup/cache.json")
        ]
        guard let cacheURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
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
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = trimmed.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        let collapsed = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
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
