import AppKit
import CryptoKit
import Foundation

// MARK: - Privacy copy

enum ArtworkPrivacyCopy {
    static let toggleTitle = "Fetch missing artwork from Apple"
    static let disclosure = "When on, displayed items missing local art send only their numeric Apple Music catalog ID to Apple (itunes.apple.com) and download covers from Apple’s CDN (mzstatic.com). Never runs during imports, tests, headless runs, or captures. Turn off anytime in Settings."
    static let shortDisclosure = "When on, only numeric Apple Music catalog IDs for displayed items missing local art are sent to Apple (itunes.apple.com) for covers (mzstatic.com)."
}

// MARK: - Process-level gating (imports, headless CLI, tests)

final class ArtworkFetchPolicy: @unchecked Sendable {
    static let shared = ArtworkFetchPolicy()

    private let lock = NSLock()
    private var processDisabled = false
    private var importInProgress = false

    private init() {}

    static var isRunningUnderTests: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil { return true }
        if env["AM_STATS_DISABLE_ARTWORK_FETCH"] == "1" { return true }
        return NSClassFromString("XCTestCase") != nil
    }

    static func setProcessDisabled(_ disabled: Bool) {
        shared.lock.lock()
        shared.processDisabled = disabled
        shared.lock.unlock()
    }

    static func setImportInProgress(_ inProgress: Bool) {
        shared.lock.lock()
        shared.importInProgress = inProgress
        shared.lock.unlock()
    }

    static var isProcessDisabled: Bool {
        shared.lock.lock()
        let blocked = shared.processDisabled || shared.importInProgress
        shared.lock.unlock()
        return blocked || isRunningUnderTests
    }

    @MainActor
    static func isLiveFetchingAllowed(settings: AppSettings = .shared) -> Bool {
        !isProcessDisabled && settings.fetchMissingArtworkFromApple
    }
}

// MARK: - HTTP transport abstraction (no live requests in tests)

protocol ArtworkHTTPTransport: Sendable {
    func fetch(url: URL) async throws -> (data: Data, statusCode: Int, retryAfterSeconds: TimeInterval?)
}

private final class SafeArtworkRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url else {
            completionHandler(nil)
            return
        }
        // Only follow HTTPS redirects that remain on Apple's lookup host or trusted CDN.
        if AppleArtworkFetcher.isAllowedLookupURL(url) || AppleArtworkFetcher.validateArtworkURL(url.absoluteString) != nil {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

final class EphemeralArtworkTransport: ArtworkHTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let redirectDelegate = SafeArtworkRedirectDelegate()

    init(timeout: TimeInterval = 10) {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpMaximumConnectionsPerHost = 1
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func fetch(url: URL) async throws -> (data: Data, statusCode: Int, retryAfterSeconds: TimeInterval?) {
        guard AppleArtworkFetcher.isAllowedLookupURL(url)
                || AppleArtworkFetcher.validateArtworkURL(url.absoluteString) != nil else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("ListeningHistory/1.0 (local artwork lookup)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, let finalURL = http.url else {
            throw URLError(.badServerResponse)
        }
        guard AppleArtworkFetcher.isAllowedLookupURL(finalURL)
                || AppleArtworkFetcher.validateArtworkURL(finalURL.absoluteString) != nil else {
            throw URLError(.unsupportedURL)
        }
        guard data.count <= AppleArtworkFetcher.maxArtworkBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        let retryAfter = AppleArtworkFetcher.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
        return (data, http.statusCode, retryAfter)
    }
}

// MARK: - Bounded remote image cache (memory + private disk)

private struct RemoteMissCache: Codable, Sendable {
    var schemaVersion: Int = 1
    var expiresAt: [String: TimeInterval] = [:]
}

private final class BoundedRemoteImageCache: @unchecked Sendable {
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
        if let idx = order.firstIndex(of: key) { order.remove(at: idx) }
        order.append(key)
        return item.image
    }

    func set(_ key: String, image: NSImage, cost: Int) {
        lock.lock()
        defer { lock.unlock() }
        let bounded = max(1, cost)
        if let existing = storage[key] {
            totalCost -= existing.cost
            if let idx = order.firstIndex(of: key) { order.remove(at: idx) }
        }
        storage[key] = (image, bounded)
        order.append(key)
        totalCost += bounded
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
}

// MARK: - AppleArtworkFetcher

/// Single-item, rate-limited, cached, and deduplicated Apple artwork fetcher.
///
/// Sends ONLY validated numeric Apple Music catalog IDs to Apple's HTTPS
/// iTunes Lookup endpoint (`itunes.apple.com/lookup?id=<digits>&country=us`)
/// and downloads artwork only from HTTPS `*.mzstatic.com` hosts. Never sends
/// song titles, artist names, album names, or bulk ID lists.
actor AppleArtworkFetcher {
    static let lookupHost = "itunes.apple.com"
    static let lookupPath = "/lookup"
    static let allowedArtworkHostSuffix = ".mzstatic.com"
    static let maxArtworkBytes = 4 * 1024 * 1024
    static let maxDiskEntries = 500
    static let maxMissEntries = 2_000
    static let notFoundTTL: TimeInterval = 24 * 3600
    static let transientErrorTTL: TimeInterval = 3600
    static let defaultMinInterval: TimeInterval = 1.0
    static let defaultCountry = "us"

    private let cacheDirectory: URL?
    private let transport: any ArtworkHTTPTransport
    private let minInterval: TimeInterval
    private let country: String
    private let clock: @Sendable () -> Date
    private let sleeper: @Sendable (TimeInterval) async throws -> Void
    private let memoryCache = BoundedRemoteImageCache()
    private let maxDiskEntries: Int

    private var missCache = RemoteMissCache()
    private var didLoadMissCache = false
    private var lastRequestDate: Date?
    private var backoffUntil: Date?
    private var inFlight: [String: SharedFetch] = [:]
    private var nextFetchToken: UInt64 = 0
    private var isQueueBusy = false
    private var queueWaiters: [CheckedContinuation<Void, Never>] = []

    private final class SharedFetch {
        let token: UInt64
        let task: Task<Data?, Never>
        var waiters: Set<UUID> = []
        init(token: UInt64, task: Task<Data?, Never>) {
            self.token = token
            self.task = task
        }
    }

    init(
        cacheDirectory: URL?,
        transport: any ArtworkHTTPTransport = EphemeralArtworkTransport(),
        minInterval: TimeInterval = AppleArtworkFetcher.defaultMinInterval,
        country: String = AppleArtworkFetcher.defaultCountry,
        maxDiskEntries: Int = AppleArtworkFetcher.maxDiskEntries,
        clock: @escaping @Sendable () -> Date = { Date() },
        sleeper: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64((seconds * 1_000_000_000).rounded()))
        }
    ) {
        self.cacheDirectory = cacheDirectory
        self.transport = transport
        self.minInterval = max(0, minInterval)
        let normalizedCountry = country.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.country = (normalizedCountry.count == 2 && normalizedCountry.allSatisfy { $0.isASCII && $0.isLowercase })
            ? normalizedCountry : Self.defaultCountry
        self.maxDiskEntries = max(1, maxDiskEntries)
        self.clock = clock
        self.sleeper = sleeper
    }

    // MARK: Strict validation helpers

    /// Accepts only positive ASCII decimal catalog IDs (1...20 digits).
    static func validatedCatalogID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 20 else { return nil }
        guard trimmed.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        guard trimmed.contains(where: { $0 != "0" }) else { return nil }
        return trimmed
    }

    static func lookupURL(for validatedID: String, country: String = defaultCountry) -> URL? {
        guard let id = validatedCatalogID(validatedID) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = lookupHost
        components.path = lookupPath
        components.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "country", value: country)
        ]
        guard let url = components.url, isAllowedLookupURL(url) else { return nil }
        return url
    }

    static func isAllowedLookupURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == lookupHost,
              components.user == nil,
              components.password == nil,
              components.port == nil || components.port == 443,
              components.path == lookupPath,
              let items = components.queryItems,
              !items.isEmpty else {
            return false
        }
        var sawID = false
        for item in items {
            switch item.name {
            case "id":
                guard !sawID, validatedCatalogID(item.value) != nil else { return false }
                sawID = true
            case "country":
                guard let value = item.value, value.count == 2,
                      value.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return false }
            default:
                return false
            }
        }
        return sawID
    }

    /// Allows only HTTPS image URLs on Apple's `*.mzstatic.com` CDN with no userinfo or odd port.
    static func validateArtworkURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty,
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host.hasSuffix(allowedArtworkHostSuffix),
              host.count > allowedArtworkHostSuffix.count,
              components.user == nil,
              components.password == nil,
              components.port == nil || components.port == 443,
              let url = components.url else {
            return nil
        }
        return url
    }

    /// Picks artworkUrl100 then artworkUrl60 and upgrades /\d+x\d+bb.(jpg|jpeg|png)$ to 600x600bb.
    static func selectArtworkURL(from lookupJSON: Data, preferLarge: Bool = true) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: lookupJSON) as? [String: Any],
              let results = root["results"] as? [[String: Any]],
              let first = results.first else {
            return nil
        }
        for key in ["artworkUrl100", "artworkUrl60"] {
            guard let url = validateArtworkURL(first[key] as? String) else { continue }
            if preferLarge, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let path = components.path
                if let range = path.range(of: #"/\d+x\d+bb\.(jpg|jpeg|png)$"#, options: [.regularExpression, .caseInsensitive]) {
                    let ext = path[range].split(separator: ".").last.map(String.init) ?? "jpg"
                    components.path = path.replacingCharacters(in: range, with: "/600x600bb.\(ext)")
                    if let upgraded = components.url, validateArtworkURL(upgraded.absoluteString) != nil {
                        return upgraded
                    }
                }
            }
            return url
        }
        return nil
    }

    static func parseRetryAfter(_ header: String?) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              let seconds = TimeInterval(raw),
              seconds.isFinite, seconds >= 0 else {
            return nil
        }
        return min(60, max(1, seconds))
    }

    static func hasSupportedImageHeader(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let bytes = [UInt8](data.prefix(12))
        // JPEG: FF D8 FF
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return true }
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes.prefix(8).elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return true }
        // WebP: RIFF....WEBP
        if bytes.count >= 12,
           bytes[0...3].elementsEqual([0x52, 0x49, 0x46, 0x46]),
           bytes[8...11].elementsEqual([0x57, 0x45, 0x42, 0x50]) {
            return true
        }
        return false
    }

    private static func decodeImage(_ data: Data) -> NSImage? {
        guard hasSupportedImageHeader(data),
              let rep = NSBitmapImageRep(data: data),
              rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
            return nil
        }
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        return image
    }

    private static func imageCost(_ image: NSImage, byteCount: Int) -> Int {
        if let rep = image.representations.first {
            return max(rep.pixelsWide * rep.pixelsHigh * 4, byteCount)
        }
        return max(1, byteCount)
    }

    // MARK: Public API

    func cachedImage(catalogID rawID: String?) -> NSImage? {
        guard let id = Self.validatedCatalogID(rawID),
              let hash = ArtworkKeyHasher.catalogID(id) else { return nil }
        return memoryCache.get(hash)
    }

    func clearMemoryCache() {
        memoryCache.removeAll()
    }

    /// Returns cached image (memory or private disk) or fetches via Apple iTunes Lookup.
    /// Deduplicates concurrent requests for the same catalog ID and cancels only when
    /// all callers for that ID have cancelled.
    func image(forCatalogID rawID: String?, allowNetwork: Bool = true) async -> NSImage? {
        guard let id = Self.validatedCatalogID(rawID),
              let keyHash = ArtworkKeyHasher.catalogID(id) else { return nil }
        if let cached = memoryCache.get(keyHash) { return cached }
        guard !Task.isCancelled else { return nil }

        if let diskData = readDiskImage(hash: keyHash), let image = Self.decodeImage(diskData) {
            memoryCache.set(keyHash, image: image, cost: Self.imageCost(image, byteCount: diskData.count))
            return image
        }

        guard allowNetwork else { return nil }
        loadMissCacheIfNeeded()
        if let expiry = missCache.expiresAt[keyHash], expiry > clock().timeIntervalSince1970 {
            return nil
        }

        let shared: SharedFetch
        if let existing = inFlight[id] {
            shared = existing
        } else {
            nextFetchToken &+= 1
            let token = nextFetchToken
            let task = Task<Data?, Never> { [weak self] in
                guard let self else { return nil }
                return await self.performSerializedFetch(catalogID: id, keyHash: keyHash)
            }
            shared = SharedFetch(token: token, task: task)
            inFlight[id] = shared
        }
        let waiterID = UUID()
        let token = shared.token
        shared.waiters.insert(waiterID)
        let fetchTask = shared.task

        let data: Data? = await withTaskCancellationHandler {
            await fetchTask.value
        } onCancel: {
            Task { await self.releaseWaiter(for: id, token: token, waiterID: waiterID, cancelled: true) }
        }
        releaseWaiter(for: id, token: token, waiterID: waiterID, cancelled: false)

        guard !Task.isCancelled, let data, let image = Self.decodeImage(data) else { return nil }
        memoryCache.set(keyHash, image: image, cost: Self.imageCost(image, byteCount: data.count))
        return image
    }

    private func releaseWaiter(for id: String, token: UInt64, waiterID: UUID, cancelled: Bool) {
        guard let shared = inFlight[id], shared.token == token else { return }
        guard shared.waiters.remove(waiterID) != nil else { return }
        if shared.waiters.isEmpty {
            if cancelled { shared.task.cancel() }
            inFlight.removeValue(forKey: id)
        }
    }

    // MARK: Serialized rate-limited fetch

    private func acquireQueueSlot() async -> Bool {
        guard isQueueBusy else {
            isQueueBusy = true
            return !Task.isCancelled
        }
        await withCheckedContinuation { continuation in
            queueWaiters.append(continuation)
        }
        return !Task.isCancelled
    }

    private func releaseQueueSlot() {
        if queueWaiters.isEmpty {
            isQueueBusy = false
        } else {
            let next = queueWaiters.removeFirst()
            next.resume()
        }
    }

    private func performSerializedFetch(catalogID id: String, keyHash: String) async -> Data? {
        guard await acquireQueueSlot() else {
            releaseQueueSlot()
            return nil
        }
        defer { releaseQueueSlot() }
        guard !Task.isCancelled else { return nil }

        // Re-check disk and negative cache after waiting in queue.
        if let diskData = readDiskImage(hash: keyHash) { return diskData }
        loadMissCacheIfNeeded()
        if let expiry = missCache.expiresAt[keyHash], expiry > clock().timeIntervalSince1970 {
            return nil
        }

        // Enforce backoff and minimum request interval.
        let now = clock()
        var waitSeconds: TimeInterval = 0
        if let backoffUntil, backoffUntil > now {
            waitSeconds = max(waitSeconds, backoffUntil.timeIntervalSince(now))
        }
        if let lastRequestDate, minInterval > 0 {
            let elapsed = now.timeIntervalSince(lastRequestDate)
            if elapsed < minInterval {
                waitSeconds = max(waitSeconds, minInterval - elapsed)
            }
        }
        if waitSeconds > 0 {
            do {
                try await sleeper(waitSeconds)
            } catch {
                return nil
            }
        }
        guard !Task.isCancelled else { return nil }
        guard let lookupURL = Self.lookupURL(for: id, country: country) else { return nil }

        lastRequestDate = clock()
        let lookupResponse: (data: Data, statusCode: Int, retryAfterSeconds: TimeInterval?)
        do {
            lookupResponse = try await transport.fetch(url: lookupURL)
        } catch {
            if !Task.isCancelled {
                recordMiss(hash: keyHash, ttl: Self.transientErrorTTL)
            }
            return nil
        }
        guard !Task.isCancelled else { return nil }

        if lookupResponse.statusCode == 429 || lookupResponse.statusCode == 503 {
            let delay = lookupResponse.retryAfterSeconds ?? max(minInterval, 5.0)
            backoffUntil = clock().addingTimeInterval(delay)
            recordMiss(hash: keyHash, ttl: Self.transientErrorTTL)
            return nil
        }
        guard (200...299).contains(lookupResponse.statusCode) else {
            recordMiss(hash: keyHash, ttl: Self.notFoundTTL)
            return nil
        }
        guard let imageURL = Self.selectArtworkURL(from: lookupResponse.data, preferLarge: true) else {
            recordMiss(hash: keyHash, ttl: Self.notFoundTTL)
            return nil
        }
        guard !Task.isCancelled else { return nil }

        let imageResponse: (data: Data, statusCode: Int, retryAfterSeconds: TimeInterval?)
        do {
            imageResponse = try await transport.fetch(url: imageURL)
        } catch {
            if !Task.isCancelled {
                recordMiss(hash: keyHash, ttl: Self.transientErrorTTL)
            }
            return nil
        }
        guard !Task.isCancelled else { return nil }
        if imageResponse.statusCode == 429 || imageResponse.statusCode == 503 {
            let delay = imageResponse.retryAfterSeconds ?? max(minInterval, 5.0)
            backoffUntil = clock().addingTimeInterval(delay)
            recordMiss(hash: keyHash, ttl: Self.transientErrorTTL)
            return nil
        }
        guard (200...299).contains(imageResponse.statusCode),
              imageResponse.data.count <= Self.maxArtworkBytes,
              Self.decodeImage(imageResponse.data) != nil else {
            recordMiss(hash: keyHash, ttl: Self.notFoundTTL)
            return nil
        }
        writeDiskImage(hash: keyHash, data: imageResponse.data)
        clearMiss(hash: keyHash)
        return imageResponse.data
    }

    // MARK: Private disk persistence (hashed keys, 0700 dir, 0600 files)

    private func ensureCacheDirectory() -> URL? {
        guard let cacheDirectory else { return nil }
        let fm = FileManager.default
        if !fm.fileExists(atPath: cacheDirectory.path) {
            try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        }
        return cacheDirectory
    }

    private func imageFileURL(hash: String) -> URL? {
        guard let cacheDirectory,
              hash.count == 64,
              hash.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else {
            return nil
        }
        return cacheDirectory.appendingPathComponent("\(hash).img", isDirectory: false)
    }

    private func missCacheURL() -> URL? {
        cacheDirectory?.appendingPathComponent("misses.json", isDirectory: false)
    }

    private func readDiskImage(hash: String) -> Data? {
        guard let url = imageFileURL(hash: hash),
              let data = try? Data(contentsOf: url),
              data.count <= Self.maxArtworkBytes else { return nil }
        return data
    }

    private func writeDiskImage(hash: String, data: Data) {
        guard ensureCacheDirectory() != nil,
              let url = imageFileURL(hash: hash) else { return }
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        evictDiskIfNeeded()
    }

    private func evictDiskIfNeeded() {
        guard let cacheDirectory else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let images = entries.filter { $0.pathExtension == "img" }
        guard images.count > maxDiskEntries else { return }
        let sorted = images.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        let excess = images.count - maxDiskEntries
        for url in sorted.prefix(excess) {
            try? fm.removeItem(at: url)
        }
    }

    private func loadMissCacheIfNeeded() {
        guard !didLoadMissCache else { return }
        didLoadMissCache = true
        guard let url = missCacheURL(),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(RemoteMissCache.self, from: data),
              decoded.schemaVersion == 1 else {
            return
        }
        let now = clock().timeIntervalSince1970
        missCache = RemoteMissCache(
            schemaVersion: 1,
            expiresAt: decoded.expiresAt.filter { $0.value > now }
        )
    }

    private func recordMiss(hash: String, ttl: TimeInterval) {
        let now = clock().timeIntervalSince1970
        missCache.expiresAt = missCache.expiresAt.filter { $0.value > now }
        missCache.expiresAt[hash] = now + ttl
        if missCache.expiresAt.count > Self.maxMissEntries {
            let trimmed = missCache.expiresAt.sorted { $0.value > $1.value }.prefix(Self.maxMissEntries)
            missCache.expiresAt = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        persistMissCache()
    }

    private func clearMiss(hash: String) {
        guard missCache.expiresAt.removeValue(forKey: hash) != nil else { return }
        persistMissCache()
    }

    private func persistMissCache() {
        guard ensureCacheDirectory() != nil,
              let url = missCacheURL(),
              let data = try? JSONEncoder().encode(missCache) else { return }
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
