import Foundation

/// Resolves ranking display names to song records from the sibling `songs.json`
/// handoff so rows can pick a representative song cover without doing file I/O
/// on the main actor. Missing, invalid, or unrelated files resolve to `nil`.
struct ArtworkCatalogIndex: Sendable {
    private struct PairKey: Hashable, Sendable {
        let title: String
        let artist: String
    }

    private let byArtist: [String: SongRecord]
    private let byPair: [PairKey: SongRecord]
    private let uniqueByTitle: [String: SongRecord]

    /// Loads and caches the songs index off the main actor for a dashboard
    /// handoff path. Only a literal `dashboard.json` sibling resolves.
    static func load(beside path: String?) async -> ArtworkCatalogIndex? {
        guard let path, let fileURL = SongsArchive.siblingURL(beside: path) else { return nil }
        return await ArtworkCatalogIndexCache.shared.load(fileURL: fileURL)
    }

    init(songs: [SongRecord]) {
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
        byArtist = artists
        byPair = pairs
        uniqueByTitle = unique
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

private actor ArtworkCatalogIndexCache {
    static let shared = ArtworkCatalogIndexCache()

    struct CacheKey: Equatable, Sendable {
        let path: String
        let modifiedAt: Date?
        let fileSize: UInt64?
        let fileNumber: UInt64?
    }

    private var cachedKey: CacheKey?
    private var cachedIndex: ArtworkCatalogIndex?

    var cachedEntryCount: Int { cachedIndex == nil ? 0 : 1 }

    func clear() {
        cachedKey = nil
        cachedIndex = nil
    }

    private func cacheKey(for fileURL: URL) -> CacheKey? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path) else { return nil }
        return CacheKey(
            path: fileURL.path,
            modifiedAt: attrs[.modificationDate] as? Date,
            fileSize: attrs[.size] as? UInt64,
            fileNumber: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }

    func load(fileURL: URL) async -> ArtworkCatalogIndex? {
        if Task.isCancelled { return nil }
        guard let key = cacheKey(for: fileURL) else {
            cachedKey = nil
            cachedIndex = nil
            return nil
        }
        if key == cachedKey, let cachedIndex { return cachedIndex }
        cachedKey = nil
        cachedIndex = nil

        let result = await Task.detached(priority: .utility) { () -> ArtworkCatalogIndex? in
            if Task.isCancelled { return nil }
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            guard let archive = SongsArchive.decode(data) else { return nil }
            guard HandoffContract.throughCompatibleWithDashboard(archive.through, inDirectoryOf: fileURL) else {
                return nil
            }
            if Task.isCancelled { return nil }
            return ArtworkCatalogIndex(songs: archive.songs)
        }.value

        if Task.isCancelled { return nil }
        guard let currentKey = cacheKey(for: fileURL), currentKey == key else { return result }
        if let result {
            cachedKey = key
            cachedIndex = result
        } else {
            cachedKey = nil
            cachedIndex = nil
        }
        return result
    }
}
