import AppKit
import CryptoKit
import Foundation
import ImageIO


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

    static func artist(name: String?) -> String? {
        let normalized = normalize(name ?? "")
        guard !normalized.isEmpty else { return nil }
        return hash(kind: "artist", parts: [normalized])
    }
}

/// Shared capped decode for all artwork paths (local album, playlist/artist, remote).
///
/// Cap rationale: the largest display anywhere in the app is 112pt = 224px at
/// 2x backing, so 512px gives a 2.3x margin and covers 256pt displays at 2x.
/// A capped 512x512 image costs 1.05MiB decoded, fitting ~30 images in the
/// 32MiB cache budget (vs ~5-6 typical full-res 1200px covers at 5.5MiB), and
/// cuts typical 1200px decodes 5.5x in pixels. A fixed cap is used rather than
/// per-size display bucketing.
enum ArtworkImageDecoder {
    static let maxPixelSize = 512

    static func decodeImage(_ data: Data) -> NSImage? {
        if let image = decodeThumbnail(data) {
            return image
        }
        // Fallback: full-resolution decode rather than failing the load.
        guard let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
            return nil
        }
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        return image
    }

    private static func decodeThumbnail(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary),
              cgImage.width > 0, cgImage.height > 0 else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
        // Preserve existing sizing semantics: image.size in points == pixels.
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        return image
    }

    /// Overflow-safe decoded cost: max(decoded RGBA bytes, encoded byteCount).
    static func cost(pixelsWide: Int, pixelsHigh: Int, byteCount: Int) -> Int {
        let width = max(0, pixelsWide)
        let height = max(0, pixelsHigh)
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (pixelBytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        let decodedCost = pixelOverflow || byteOverflow ? Int.max : pixelBytes
        return max(max(0, byteCount), decodedCost)
    }

    static func cost(for image: NSImage, byteCount: Int) -> Int {
        if let rep = image.representations.first {
            return cost(pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, byteCount: byteCount)
        }
        return max(1, byteCount)
    }
}


/// Local-only cache for extracted playlist covers (`<artworkRoot>/playlists/`)
/// and artist portraits (`<artworkRoot>/artists/`). Uses `artwork-key-v1`
/// hashing and never touches the network.
final class PlaylistArtworkStore: @unchecked Sendable {
    static let supportedExtensions = ["jpg", "png", "jpeg", "webp", "heic", "tiff"]
    let directoryURL: URL
    let fallbackDirectoryURL: URL?
    private let keyBuilder: @Sendable (String?) -> String?
    private let cache: BoundedImageCache
    private let negativeLock = NSLock()
    private var negativeOrder: [String] = []
    private var negativeKeys: Set<String> = []
    private let negativeEntryLimit: Int

    init(
        directoryURL: URL,
        fallbackDirectoryURL: URL? = nil,
        keyBuilder: @escaping @Sendable (String?) -> String? = ArtworkKeyHasher.playlist(title:),
        cacheEntryLimit: Int = 32,
        cacheByteLimit: Int = 16 * 1024 * 1024
    ) {
        self.directoryURL = directoryURL
        self.fallbackDirectoryURL = fallbackDirectoryURL
        self.keyBuilder = keyBuilder
        self.cache = BoundedImageCache(maxEntries: cacheEntryLimit, maxBytes: cacheByteLimit)
        self.negativeEntryLimit = max(1, cacheEntryLimit)
    }

    /// Memory-only probe; never touches disk.
    func cachedImage(title: String?) -> NSImage? {
        guard let key = keyBuilder(title) else { return nil }
        return cache.get(key)
    }

    func clearCache() {
        cache.removeAll()
        negativeLock.lock()
        defer { negativeLock.unlock() }
        negativeOrder.removeAll()
        negativeKeys.removeAll()
    }

    private func isNegativeCached(_ key: String) -> Bool {
        negativeLock.lock()
        defer { negativeLock.unlock() }
        guard negativeKeys.contains(key) else { return false }
        if let index = negativeOrder.firstIndex(of: key) {
            negativeOrder.remove(at: index)
            negativeOrder.append(key)
        }
        return true
    }

    private func recordNegative(_ key: String) {
        negativeLock.lock()
        defer { negativeLock.unlock() }
        if negativeKeys.contains(key) {
            if let index = negativeOrder.firstIndex(of: key) {
                negativeOrder.remove(at: index)
                negativeOrder.append(key)
            }
            return
        }
        negativeKeys.insert(key)
        negativeOrder.append(key)
        while negativeOrder.count > negativeEntryLimit {
            let oldest = negativeOrder.removeFirst()
            negativeKeys.remove(oldest)
        }
    }

    private func removeNegative(_ key: String) {
        negativeLock.lock()
        defer { negativeLock.unlock() }
        guard negativeKeys.remove(key) != nil else { return }
        if let index = negativeOrder.firstIndex(of: key) {
            negativeOrder.remove(at: index)
        }
    }

    static func directoryURL(beside snapshotURL: URL, subdirectory: String = "playlists") -> URL {
        ArtworkStore.artworkRootURL(beside: snapshotURL)
            .appendingPathComponent(subdirectory, isDirectory: true)
    }

    func image(title: String?) async -> NSImage? {
        guard let key = keyBuilder(title), !Task.isCancelled else { return nil }
        if let cached = cache.get(key) { return cached }
        if isNegativeCached(key) { return nil }
        let directories = [directoryURL, fallbackDirectoryURL].compactMap { $0 }
        guard !directories.isEmpty else { return nil }
        let task = Task.detached(priority: .userInitiated) { () -> (NSImage, Int)? in
            let fm = FileManager.default
            for directory in directories {
                for ext in Self.supportedExtensions {
                    if Task.isCancelled { return nil }
                    let candidate = directory.appendingPathComponent("\(key).\(ext)", isDirectory: false)
                    guard fm.fileExists(atPath: candidate.path),
                          let values = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
                          values.isSymbolicLink != true,
                          values.isRegularFile == true,
                          let data = try? Data(contentsOf: candidate),
                          !data.isEmpty,
                          let image = ArtworkImageDecoder.decodeImage(data) else {
                        continue
                    }
                    let cost = ArtworkImageDecoder.cost(for: image, byteCount: data.count)
                    return (image, cost)
                }
            }
            return nil
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        // Cancellation must not poison the negative cache; only a completed
        // miss (no file in either directory) is recorded.
        guard !Task.isCancelled else { return nil }
        guard let (image, cost) = result else {
            recordNegative(key)
            return nil
        }
        removeNegative(key)
        cache.set(key, image: image, cost: cost)
        return image
    }
}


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

    static func artworkRootURL(beside snapshotURL: URL) -> URL {
        let directory = snapshotURL.deletingLastPathComponent()
        let root = SnapshotResolver.isGeneration(directory)
            ? directory.deletingLastPathComponent().deletingLastPathComponent() : directory
        return root.appendingPathComponent("artwork", isDirectory: true)
    }

    static func manifestURL(beside snapshotURL: URL) -> URL {
        artworkRootURL(beside: snapshotURL).appendingPathComponent("manifest.json", isDirectory: false)
    }

    static func load(beside snapshotURL: URL) -> ArtworkStore? {
        load(manifestURL: manifestURL(beside: snapshotURL))
    }

    static func loadAsync(beside snapshotURL: URL) async -> ArtworkStore? {
        let url = manifestURL(beside: snapshotURL)
        return await Task.detached(priority: .utility) {
            load(manifestURL: url)
        }.value
    }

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
        guard let image = ArtworkImageDecoder.decodeImage(data) else { return nil }
        cache.set(entry.id, image: image, cost: ArtworkImageDecoder.cost(for: image, byteCount: data.count))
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


enum ArtworkCacheBucket: String, CaseIterable, Identifiable, Sendable {
    case local
    case remote
    case playlists

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: return "Music.app local"
        case .remote: return "Apple CDN"
        case .playlists: return "Playlists"
        }
    }
}

struct ArtworkCacheStats: Equatable, Sendable {
    let totalBytes: Int64
    let localBytes: Int64
    let remoteBytes: Int64
    let playlistsBytes: Int64
    let localCount: Int
    let remoteCount: Int
    let playlistsCount: Int
    let cacheDirectoryURL: URL

    var totalCount: Int {
        localCount + remoteCount + playlistsCount
    }

    var isEmpty: Bool {
        totalCount == 0
    }

    func bytes(for bucket: ArtworkCacheBucket) -> Int64 {
        switch bucket {
        case .local: return localBytes
        case .remote: return remoteBytes
        case .playlists: return playlistsBytes
        }
    }

    func count(for bucket: ArtworkCacheBucket) -> Int {
        switch bucket {
        case .local: return localCount
        case .remote: return remoteCount
        case .playlists: return playlistsCount
        }
    }
}

struct ArtworkCachePreviewItem: Identifiable, Equatable, Sendable {
    let id: String
    let bucket: ArtworkCacheBucket
    let pixelWidth: Int
    let pixelHeight: Int
    let byteSize: Int64
    let fileURL: URL

    var fileName: String { fileURL.lastPathComponent }

    var pixelDescription: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "Unknown" }
        return "\(pixelWidth)×\(pixelHeight)"
    }
}

enum ArtworkCacheError: Error, Equatable {
    case clearFailed
}

/// App-wide storage root. Defaults to ~/Library/Caches/ListeningHistory/artwork/
/// with env override `AM_STATS_ARTWORK_CACHE_DIR` and a XCTest-safe temp dir fallback.
final class AppArtworkCache: @unchecked Sendable {
    static let environmentOverrideKey = "AM_STATS_ARTWORK_CACHE_DIR"
    static let shared = AppArtworkCache()

    let directoryURL: URL
    let fileManager: FileManager

    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directoryURL = directoryURL ?? Self.resolveDefaultDirectoryURL(fileManager: fileManager)
    }

    static func resolveDefaultDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        if let override = environment[environmentOverrideKey], !override.isEmpty {
            return URL(fileURLWithPath: override).standardizedFileURL
        }
        let runningUnderTests = environment["XCTestConfigurationFilePath"] != nil
            || environment["AM_STATS_DISABLE_ARTWORK_FETCH"] == "1"
            || NSClassFromString("XCTestCase") != nil
        if runningUnderTests {
            return fileManager.temporaryDirectory
                .appendingPathComponent("ListeningHistoryArtworkCacheTests", isDirectory: true)
                .appendingPathComponent("artwork", isDirectory: true)
                .standardizedFileURL
        }
        let cachesDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return cachesDirectory
            .appendingPathComponent("ListeningHistory", isDirectory: true)
            .appendingPathComponent("artwork", isDirectory: true)
            .standardizedFileURL
    }

    var localDirectoryURL: URL {
        directoryURL.appendingPathComponent("local", isDirectory: true)
    }

    var remoteDirectoryURL: URL {
        directoryURL.appendingPathComponent("remote", isDirectory: true)
    }

    var playlistsDirectoryURL: URL {
        directoryURL.appendingPathComponent("playlists", isDirectory: true)
    }

    var localManifestURL: URL {
        localDirectoryURL.appendingPathComponent("manifest.json", isDirectory: false)
    }

    func directoryURL(for bucket: ArtworkCacheBucket) -> URL {
        switch bucket {
        case .local: return localDirectoryURL
        case .remote: return remoteDirectoryURL
        case .playlists: return playlistsDirectoryURL
        }
    }

    func ensureDirectories() throws {
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        for bucket in ArtworkCacheBucket.allCases {
            let bucketURL = directoryURL(for: bucket)
            try fileManager.createDirectory(
                at: bucketURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bucketURL.path)
        }
    }

    func clearBucket(_ bucket: ArtworkCacheBucket) throws {
        let bucketURL = directoryURL(for: bucket)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: bucketURL.path, isDirectory: &isDirectory) else {
            return
        }
        if let values = try? bucketURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink == true {
            throw ArtworkCacheError.clearFailed
        }
        guard isDirectory.boolValue else {
            throw ArtworkCacheError.clearFailed
        }
        do {
            let contents = try fileManager.contentsOfDirectory(
                at: bucketURL,
                includingPropertiesForKeys: nil,
                options: []
            )
            for item in contents {
                try fileManager.removeItem(at: item)
            }
        } catch {
            throw ArtworkCacheError.clearFailed
        }
    }
}

/// Privacy-safe async inspector over AppArtworkCache.
final class ArtworkCacheInspector: @unchecked Sendable {
    static let shared = ArtworkCacheInspector()
    let cache: AppArtworkCache

    var cacheDirectoryURL: URL { cache.directoryURL }

    init(cache: AppArtworkCache = AppArtworkCache()) {
        self.cache = cache
    }

    convenience init(cacheDirectoryURL: URL) {
        self.init(cache: AppArtworkCache(directoryURL: cacheDirectoryURL))
    }

    func stats() async -> ArtworkCacheStats {
        let cache = self.cache
        return await Task.detached(priority: .utility) {
            ArtworkCacheScanner.stats(cache: cache)
        }.value
    }

    func cachedEntries(limit: Int = 200) async -> [ArtworkCachePreviewItem] {
        guard limit > 0 else { return [] }
        let cache = self.cache
        return await Task.detached(priority: .utility) {
            ArtworkCacheScanner.previewItems(cache: cache, limit: limit)
        }.value
    }

    func clearRemoteCache() async throws {
        let cache = self.cache
        try await Task.detached(priority: .utility) {
            try cache.clearBucket(.remote)
        }.value
    }

    func clearAllCache() async throws {
        let cache = self.cache
        try await Task.detached(priority: .utility) {
            var firstError: Error?
            for bucket in [ArtworkCacheBucket.local, .remote, .playlists] {
                do {
                    try cache.clearBucket(bucket)
                } catch {
                    if firstError == nil {
                        firstError = error
                    }
                }
            }
            if let firstError {
                throw firstError
            }
        }.value
    }
}

private enum ArtworkCacheScanner {
    private struct FileRecord {
        let fileURL: URL
        let relativePath: String
        let byteSize: Int64
        let modificationDate: Date
    }

    private struct LocalRecord {
        let entry: ArtworkEntry
        let fileURL: URL
        let byteSize: Int64
        let modificationDate: Date
    }

    private struct SortablePreview {
        let item: ArtworkCachePreviewItem
        let modificationDate: Date
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(".."), !path.contains("\0") else {
            return false
        }
        return true
    }

    private static func regularFileInfo(at url: URL) -> (byteSize: Int64, modificationDate: Date)? {
        guard let values = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        ),
            values.isRegularFile == true,
            values.isSymbolicLink != true else {
            return nil
        }
        return (
            Int64(max(0, values.fileSize ?? 0)),
            values.contentModificationDate ?? .distantPast
        )
    }

    private static func pixelDimensions(of url: URL) -> (width: Int, height: Int) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let rawProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, options),
              let properties = rawProperties as? [CFString: Any] else {
            return (0, 0)
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (max(0, width), max(0, height))
    }

    private static func localRecords(cache: AppArtworkCache) -> [LocalRecord] {
        let manifestURL = cache.localManifestURL
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(ArtworkManifest.self, from: data) else {
            return []
        }
        let directory = cache.localDirectoryURL
        var records: [LocalRecord] = []
        records.reserveCapacity(manifest.entries.count)
        for entry in manifest.entries {
            guard isSafeRelativePath(entry.file), entry.file != "manifest.json" else { continue }
            let fileURL = directory.appendingPathComponent(entry.file, isDirectory: false)
            guard fileURL.standardizedFileURL != cache.localManifestURL.standardizedFileURL else { continue }
            guard let info = regularFileInfo(at: fileURL) else { continue }
            records.append(
                LocalRecord(
                    entry: entry,
                    fileURL: fileURL,
                    byteSize: info.byteSize,
                    modificationDate: info.modificationDate
                )
            )
        }
        return records
    }

    private static func directFileRecords(
        directory: URL,
        allowedExtensions: Set<String>,
        cache: AppArtworkCache
    ) -> [FileRecord] {
        guard let names = try? cache.fileManager.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        var records: [FileRecord] = []
        for name in names {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            let ext = url.pathExtension.lowercased()
            guard allowedExtensions.contains(ext) else { continue }
            guard let info = regularFileInfo(at: url) else { continue }
            records.append(
                FileRecord(
                    fileURL: url,
                    relativePath: name,
                    byteSize: info.byteSize,
                    modificationDate: info.modificationDate
                )
            )
        }
        return records
    }

    private static func remoteRecords(cache: AppArtworkCache) -> [FileRecord] {
        directFileRecords(
            directory: cache.remoteDirectoryURL,
            allowedExtensions: ["img"],
            cache: cache
        )
    }

    private static func playlistRecords(cache: AppArtworkCache) -> [FileRecord] {
        directFileRecords(
            directory: cache.playlistsDirectoryURL,
            allowedExtensions: Set(PlaylistArtworkStore.supportedExtensions.map { $0.lowercased() }),
            cache: cache
        )
    }

    static func stats(cache: AppArtworkCache) -> ArtworkCacheStats {
        let local = localRecords(cache: cache)
        let remote = remoteRecords(cache: cache)
        let playlists = playlistRecords(cache: cache)
        let localBytes = local.reduce(Int64(0)) { $0 + $1.byteSize }
        let remoteBytes = remote.reduce(Int64(0)) { $0 + $1.byteSize }
        let playlistsBytes = playlists.reduce(Int64(0)) { $0 + $1.byteSize }
        return ArtworkCacheStats(
            totalBytes: localBytes + remoteBytes + playlistsBytes,
            localBytes: localBytes,
            remoteBytes: remoteBytes,
            playlistsBytes: playlistsBytes,
            localCount: local.count,
            remoteCount: remote.count,
            playlistsCount: playlists.count,
            cacheDirectoryURL: cache.directoryURL
        )
    }

    static func previewItems(cache: AppArtworkCache, limit: Int) -> [ArtworkCachePreviewItem] {
        guard limit > 0 else { return [] }
        var candidates: [SortablePreview] = []

        func append(
            bucket: ArtworkCacheBucket,
            relativeID: String,
            fileURL: URL,
            byteSize: Int64,
            modificationDate: Date,
            dimensions: (width: Int, height: Int)
        ) {
            let item = ArtworkCachePreviewItem(
                id: "\(bucket.rawValue)/\(relativeID)",
                bucket: bucket,
                pixelWidth: dimensions.width,
                pixelHeight: dimensions.height,
                byteSize: byteSize,
                fileURL: fileURL
            )
            candidates.append(SortablePreview(item: item, modificationDate: modificationDate))
        }

        for record in localRecords(cache: cache) {
            let dimensions = record.entry.width > 0 && record.entry.height > 0
                ? (record.entry.width, record.entry.height)
                : pixelDimensions(of: record.fileURL)
            append(
                bucket: .local,
                relativeID: record.entry.file,
                fileURL: record.fileURL,
                byteSize: record.byteSize,
                modificationDate: record.modificationDate,
                dimensions: dimensions
            )
        }
        for record in remoteRecords(cache: cache) {
            append(
                bucket: .remote,
                relativeID: record.relativePath,
                fileURL: record.fileURL,
                byteSize: record.byteSize,
                modificationDate: record.modificationDate,
                dimensions: pixelDimensions(of: record.fileURL)
            )
        }
        for record in playlistRecords(cache: cache) {
            append(
                bucket: .playlists,
                relativeID: record.relativePath,
                fileURL: record.fileURL,
                byteSize: record.byteSize,
                modificationDate: record.modificationDate,
                dimensions: pixelDimensions(of: record.fileURL)
            )
        }

        candidates.sort { lhs, rhs in
            if lhs.modificationDate != rhs.modificationDate {
                return lhs.modificationDate > rhs.modificationDate
            }
            if lhs.item.bucket.rawValue != rhs.item.bucket.rawValue {
                return lhs.item.bucket.rawValue < rhs.item.bucket.rawValue
            }
            if lhs.item.fileName != rhs.item.fileName {
                return lhs.item.fileName < rhs.item.fileName
            }
            return lhs.item.id < rhs.item.id
        }
        return Array(candidates.prefix(limit)).map(\.item)
    }
}
