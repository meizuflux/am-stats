import AppKit
import CryptoKit
import Foundation

// MARK: - Manifest model

/// Mirrors the schemaVersion 1 manifest written by MusicLibraryBridge.
/// Entries contain hashed keys and content-hash file names only; no raw
/// album, artist, title, catalog ID, or file path is stored in the manifest.
struct ArtworkManifest: Equatable, Sendable, Codable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let source: String
    let entries: [ArtworkEntry]
    let index: ArtworkIndex

    init(schemaVersion: Int = ArtworkManifest.currentSchemaVersion, source: String, entries: [ArtworkEntry], index: ArtworkIndex) {
        self.schemaVersion = schemaVersion
        self.source = source
        self.entries = entries
        self.index = index
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, source, entries, index
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw ArtworkStoreError.unsupportedSchema(version)
        }
        self.schemaVersion = version
        self.source = try container.decode(String.self, forKey: .source)
        self.entries = try container.decode([ArtworkEntry].self, forKey: .entries)
        self.index = try container.decode(ArtworkIndex.self, forKey: .index)
    }
}

struct ArtworkEntry: Equatable, Sendable, Codable {
    let id: String
    let file: String
    let contentHash: String
    let source: String
    let sourceFormat: String
    let format: String
    let byteSize: Int
    let width: Int
    let height: Int
}

struct ArtworkIndex: Equatable, Sendable, Codable {
    let albumArtist: [String: String]
    let titleArtist: [String: String]
    let catalogId: [String: String]

    init(albumArtist: [String: String] = [:], titleArtist: [String: String] = [:], catalogId: [String: String] = [:]) {
        self.albumArtist = albumArtist
        self.titleArtist = titleArtist
        self.catalogId = catalogId
    }
}

/// Privacy-safe errors: never include file paths, album names, or artwork titles.
enum ArtworkStoreError: Error, Equatable {
    case invalidManifest
    case unsupportedSchema(Int)
    case invalidArtworkFile
}

// MARK: - Key hashing (matches MusicLibraryBridgeCore/ArtworkManifest.swift)

enum ArtworkKeyHasher {
    static let versionPrefix = "artwork-key-v1"

    static func normalize(_ value: String) -> String {
        let folded = value.precomposedStringWithCanonicalMapping.lowercased()
        return folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func hash(kind: String, parts: [String]) -> String {
        let joined = ([versionPrefix, kind] + parts).joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func albumArtist(album: String?, artist: String?) -> String? {
        let normalizedAlbum = normalize(album ?? "")
        guard !normalizedAlbum.isEmpty else { return nil }
        return hash(kind: "albumArtist", parts: [normalizedAlbum, normalize(artist ?? "")])
    }

    static func titleArtist(title: String?, artist: String?) -> String? {
        let normalizedTitle = normalize(title ?? "")
        guard !normalizedTitle.isEmpty else { return nil }
        return hash(kind: "titleArtist", parts: [normalizedTitle, normalize(artist ?? "")])
    }

    static func catalogID(_ identifier: String?) -> String? {
        let normalized = normalize(identifier ?? "")
        guard !normalized.isEmpty else { return nil }
        return hash(kind: "catalogId", parts: [normalized])
    }

    static func playlist(title: String?) -> String? {
        let normalized = normalize(title ?? "")
        guard !normalized.isEmpty else { return nil }
        return hash(kind: "playlist", parts: [normalized])
    }
}

/// Local-only cache for custom playlist covers extracted from Music.app into
/// `<artworkRoot>/playlists/<sha256>.<ext>`. Uses the same `artwork-key-v1`
/// hashing as `ArtworkKeyHasher` and never touches the network.
final class PlaylistArtworkStore: @unchecked Sendable {
    static let supportedExtensions = ["jpg", "png", "jpeg", "webp", "heic"]
    let directoryURL: URL
    private let cache: BoundedImageCache

    init(directoryURL: URL, cacheEntryLimit: Int = 32, cacheByteLimit: Int = 16 * 1024 * 1024) {
        self.directoryURL = directoryURL
        self.cache = BoundedImageCache(maxEntries: cacheEntryLimit, maxBytes: cacheByteLimit)
    }

    static func directoryURL(beside snapshotURL: URL) -> URL {
        ArtworkStore.artworkRootURL(beside: snapshotURL)
            .appendingPathComponent("playlists", isDirectory: true)
    }

    func image(title: String?) async -> NSImage? {
        guard let key = ArtworkKeyHasher.playlist(title: title), !Task.isCancelled else { return nil }
        if let cached = cache.get(key) { return cached }
        let directory = directoryURL
        let task = Task.detached(priority: .userInitiated) { () -> (NSImage, Int)? in
            let fm = FileManager.default
            for ext in Self.supportedExtensions {
                if Task.isCancelled { return nil }
                let candidate = directory.appendingPathComponent("\(key).\(ext)", isDirectory: false)
                guard fm.fileExists(atPath: candidate.path),
                      let values = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]),
                      values.isSymbolicLink != true,
                      let data = try? Data(contentsOf: candidate),
                      !data.isEmpty,
                      let rep = NSBitmapImageRep(data: data),
                      rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
                    continue
                }
                let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
                image.addRepresentation(rep)
                let cost = max(data.count, rep.pixelsWide * rep.pixelsHigh * 4)
                return (image, cost)
            }
            return nil
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, let (image, cost) = result else { return nil }
        cache.set(key, image: image, cost: cost)
        return image
    }
}

// MARK: - Bounded thread-safe LRU cache

final class BoundedImageCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: (image: NSImage, cost: Int)] = [:]
    private var order: [String] = []
    private let maxEntries: Int
    private let maxBytes: Int
    private var totalCost = 0

    init(maxEntries: Int = 64, maxBytes: Int = 32 * 1024 * 1024) {
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
    }

    func get(_ key: String) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let item = storage[key] else { return nil }
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
        return item.image
    }

    func set(_ key: String, image: NSImage, cost: Int) {
        lock.lock()
        defer { lock.unlock() }
        let boundedCost = min(max(1, cost), maxBytes)
        if let existing = storage[key] {
            totalCost -= existing.cost
            if let index = order.firstIndex(of: key) {
                order.remove(at: index)
            }
        }
        storage[key] = (image, boundedCost)
        order.append(key)
        let (addedCost, overflow) = totalCost.addingReportingOverflow(boundedCost)
        totalCost = overflow ? Int.max : addedCost
        while order.count > maxEntries || totalCost > maxBytes {
            let oldest = order.removeFirst()
            if let removed = storage.removeValue(forKey: oldest) {
                totalCost -= removed.cost
            }
            if order.isEmpty { break }
        }
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
        order.removeAll()
        totalCost = 0
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }
}

// MARK: - ArtworkStore

/// Local-first artwork lookup and image loader for one private manifest.
///
/// The store is immutable after loading and safe to share across tasks. It
/// never performs network requests, never exposes raw manifest values in
/// errors, and returns `nil` for absent, invalid, or missing artwork files.
final class ArtworkStore: @unchecked Sendable {
    static let defaultCacheEntryLimit = 64
    static let defaultCacheByteLimit = 32 * 1024 * 1024

    let manifestURL: URL
    let manifest: ArtworkManifest
    private let entriesByID: [String: ArtworkEntry]
    private let cache: BoundedImageCache
    private let dataLoader: @Sendable (URL) throws -> Data

    /// Returns the shared artwork directory beside a dashboard snapshot (independent of generation UUID).
    static func artworkRootURL(beside snapshotURL: URL) -> URL {
        let directory = snapshotURL.deletingLastPathComponent()
        let root = SnapshotGeneration.isGeneration(directory)
            ? directory.deletingLastPathComponent().deletingLastPathComponent() : directory
        return root.appendingPathComponent("artwork", isDirectory: true)
    }

    /// Returns the manifest location beside a dashboard snapshot.
    static func manifestURL(beside snapshotURL: URL) -> URL {
        artworkRootURL(beside: snapshotURL).appendingPathComponent("manifest.json", isDirectory: false)
    }

    /// Loads a store beside `dashboard.json`; returns `nil` when absent or invalid.
    static func load(beside snapshotURL: URL) -> ArtworkStore? {
        load(manifestURL: manifestURL(beside: snapshotURL))
    }

    /// Loads off the calling context for dashboard startup.
    static func loadAsync(beside snapshotURL: URL) async -> ArtworkStore? {
        let url = manifestURL(beside: snapshotURL)
        return await Task.detached(priority: .utility) {
            load(manifestURL: url)
        }.value
    }

    /// Loads and validates a manifest; returns `nil` for missing/invalid input.
    static func load(
        manifestURL: URL,
        cacheEntryLimit: Int = defaultCacheEntryLimit,
        cacheByteLimit: Int = defaultCacheByteLimit,
        dataLoader: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) -> ArtworkStore? {
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        do {
            let decoder = JSONDecoder()
            let manifest = try decoder.decode(ArtworkManifest.self, from: data)
            return try ArtworkStore(
                manifest: manifest,
                manifestURL: manifestURL,
                cacheEntryLimit: cacheEntryLimit,
                cacheByteLimit: cacheByteLimit,
                dataLoader: dataLoader
            )
        } catch {
            // Invalid JSON, schema mismatch, unsafe paths, dangling index references.
            return nil
        }
    }

    /// Strict initializer used by tests and callers that want an explicit error.
    init(
        manifest: ArtworkManifest,
        manifestURL: URL,
        cacheEntryLimit: Int = ArtworkStore.defaultCacheEntryLimit,
        cacheByteLimit: Int = ArtworkStore.defaultCacheByteLimit,
        dataLoader: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) throws {
        guard manifest.schemaVersion == ArtworkManifest.currentSchemaVersion else {
            throw ArtworkStoreError.unsupportedSchema(manifest.schemaVersion)
        }
        var byID: [String: ArtworkEntry] = [:]
        for entry in manifest.entries {
            guard Self.isSafeRelativePath(entry.file), byID[entry.id] == nil else {
                throw ArtworkStoreError.invalidArtworkFile
            }
            byID[entry.id] = entry
        }
        for map in [manifest.index.albumArtist, manifest.index.titleArtist, manifest.index.catalogId] {
            for (_, entryID) in map where byID[entryID] == nil {
                throw ArtworkStoreError.invalidManifest
            }
        }
        self.manifest = manifest
        self.manifestURL = manifestURL
        self.entriesByID = byID
        self.cache = BoundedImageCache(maxEntries: cacheEntryLimit, maxBytes: cacheByteLimit)
        self.dataLoader = dataLoader
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(".."), !path.contains("\0") else {
            return false
        }
        return true
    }

    // MARK: Lookup

    func entry(album: String?, artist: String?) -> ArtworkEntry? {
        guard let key = ArtworkKeyHasher.albumArtist(album: album, artist: artist) else { return nil }
        guard let id = manifest.index.albumArtist[key] else { return nil }
        return entriesByID[id]
    }

    func entry(title: String?, artist: String?) -> ArtworkEntry? {
        guard let key = ArtworkKeyHasher.titleArtist(title: title, artist: artist) else { return nil }
        guard let id = manifest.index.titleArtist[key] else { return nil }
        return entriesByID[id]
    }

    func entry(catalogID: String?) -> ArtworkEntry? {
        guard let key = ArtworkKeyHasher.catalogID(catalogID) else { return nil }
        guard let id = manifest.index.catalogId[key] else { return nil }
        return entriesByID[id]
    }

    var entryCount: Int { entriesByID.count }
    var cachedImageCount: Int { cache.count() }

    // MARK: Image loading

    private func fileURL(for entry: ArtworkEntry) -> URL? {
        guard Self.isSafeRelativePath(entry.file) else { return nil }
        return manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file, isDirectory: false)
    }

    func cachedImage(for entry: ArtworkEntry) -> NSImage? {
        cache.get(entry.id)
    }

    func prepareImage(for entry: ArtworkEntry) async {
        _ = await loadImage(for: entry)
    }

    /// Loads and caches an image off the main thread; cancellation returns nil
    /// without poisoning the cache.
    func loadImage(for entry: ArtworkEntry) async -> NSImage? {
        if let cached = cache.get(entry.id) { return cached }
        guard !Task.isCancelled, let url = fileURL(for: entry) else { return nil }
        let loader = dataLoader
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let data = try loader(url)
            try Task.checkCancellation()
            return data
        }
        let data: Data? = await withTaskCancellationHandler {
            try? await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, let data, !data.isEmpty else { return nil }
        guard let image = Self.decodeImage(data) else { return nil }
        cache.set(entry.id, image: image, cost: Self.pixelCost(for: entry))
        return image
    }

    /// Clamped cache cost for an entry. Manifest dimensions and byte sizes are
    /// unvalidated input, so use checked math and clamp negatives to zero.
    static func pixelCost(for entry: ArtworkEntry) -> Int {
        let width = max(0, entry.width)
        let height = max(0, entry.height)
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (pixelBytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        let decodedCost = pixelOverflow || byteOverflow ? Int.max : pixelBytes
        return max(max(0, entry.byteSize), decodedCost)
    }

    private static func decodeImage(_ data: Data) -> NSImage? {
        guard let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
            return nil
        }
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        return image
    }

    func image(album: String?, artist: String?) async -> NSImage? {
        guard let entry = entry(album: album, artist: artist) else { return nil }
        return await loadImage(for: entry)
    }

    func image(title: String?, artist: String?) async -> NSImage? {
        guard let entry = entry(title: title, artist: artist) else { return nil }
        return await loadImage(for: entry)
    }

    func image(catalogID: String?) async -> NSImage? {
        guard let entry = entry(catalogID: catalogID) else { return nil }
        return await loadImage(for: entry)
    }

    func clearCache() {
        cache.removeAll()
    }
}
