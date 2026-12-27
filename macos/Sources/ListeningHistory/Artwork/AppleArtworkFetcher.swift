import AppKit
import CoreFoundation
import CryptoKit
import Foundation

// MARK: - Privacy copy

enum ArtworkPrivacyCopy {
    static let toggleTitle = "Fetch missing artwork from Apple"
    static let disclosure = "When on, displayed items missing local art send only their numeric Apple Music catalog ID to Apple (itunes.apple.com) and download covers from Apple’s CDN (mzstatic.com). Never runs during imports, tests, headless runs, or captures."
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
    static let maxBatchLookupIDs = 40
    static let maxDiskEntries = 500
    static let maxMissEntries = 2_000
    static let notFoundTTL: TimeInterval = 24 * 3600
    static let transientErrorTTL: TimeInterval = 3600
    static let defaultMinInterval: TimeInterval = 1.0
    static let defaultCountry = "us"

    private let cacheDirectory: URL?
    private let fallbackCacheDirectories: [URL]
    private let transport: any ArtworkHTTPTransport
    private let minInterval: TimeInterval
    private let country: String
    private let clock: @Sendable () -> Date
    private let sleeper: @Sendable (TimeInterval) async throws -> Void
    private let memoryCache = BoundedImageCache()
    private let maxDiskEntries: Int
    private let maxDiskBytesProvider: @Sendable () -> Int?

    private var missCache = RemoteMissCache()
    private var didLoadMissCache = false
    private var lastRequestDate: Date?
    private var backoffUntil: Date?
    private var inFlight: [String: SharedFetch] = [:]
    private var nextFetchToken: UInt64 = 0
    private var nextQueueSeq: UInt64 = 0
    private var isQueueBusy = false
    private var queueWaiters: [(priority: Int, seq: UInt64, continuation: CheckedContinuation<Void, Never>)] = []

    private final class FetchChunkGroup {
        let token: UInt64
        let task: Task<[String: Data], Never>
        private var activeIDs: Set<String>

        init(token: UInt64, task: Task<[String: Data], Never>, ids: [String]) {
            self.token = token
            self.task = task
            self.activeIDs = Set(ids)
        }

        func markInactive(_ id: String) {
            activeIDs.remove(id)
            if activeIDs.isEmpty {
                task.cancel()
            }
        }
    }

    private final class SharedFetch {
        let token: UInt64
        let task: Task<Data?, Never>
        var waiters: Set<UUID> = []
        let group: FetchChunkGroup?
        init(token: UInt64, task: Task<Data?, Never>, group: FetchChunkGroup? = nil) {
            self.token = token
            self.task = task
            self.group = group
        }
    }

    init(
        cacheDirectory: URL?,
        fallbackCacheDirectories: [URL] = [],
        transport: any ArtworkHTTPTransport = EphemeralArtworkTransport(),
        minInterval: TimeInterval = AppleArtworkFetcher.defaultMinInterval,
        country: String = AppleArtworkFetcher.defaultCountry,
        maxDiskEntries: Int = AppleArtworkFetcher.maxDiskEntries,
        maxDiskBytesProvider: @escaping @Sendable () -> Int? = { ArtworkCacheLimit.currentMaxBytes() },
        clock: @escaping @Sendable () -> Date = { Date() },
        sleeper: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64((seconds * 1_000_000_000).rounded()))
        }
    ) {
        self.cacheDirectory = cacheDirectory
        self.fallbackCacheDirectories = fallbackCacheDirectories
        self.transport = transport
        self.minInterval = max(0, minInterval)
        let normalizedCountry = country.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.country = (normalizedCountry.count == 2 && normalizedCountry.allSatisfy { $0.isASCII && $0.isLowercase })
            ? normalizedCountry : Self.defaultCountry
        self.maxDiskEntries = max(1, maxDiskEntries)
        self.maxDiskBytesProvider = maxDiskBytesProvider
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

    private static func validatedBatchIDList(_ value: String) -> [String]? {
        let segments = value.split(separator: ",", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.count <= maxBatchLookupIDs else { return nil }
        var seen = Set<String>()
        var ids: [String] = []
        ids.reserveCapacity(segments.count)
        for segment in segments {
            guard let id = validatedCatalogID(String(segment)), seen.insert(id).inserted else { return nil }
            ids.append(id)
        }
        return ids
    }

    /// Validates, drops invalid entries, and dedupes preserving first-seen order.
    static func normalizedBatchCatalogIDs(_ rawIDs: [String]) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        ids.reserveCapacity(rawIDs.count)
        for raw in rawIDs {
            guard let id = validatedCatalogID(raw), seen.insert(id).inserted else { continue }
            ids.append(id)
        }
        return ids
    }

    static func lookupURL(forCatalogIDs rawIDs: [String], country: String = defaultCountry) -> URL? {
        let ids = normalizedBatchCatalogIDs(rawIDs)
        guard !ids.isEmpty, ids.count <= maxBatchLookupIDs else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = lookupHost
        components.path = lookupPath
        components.queryItems = [
            URLQueryItem(name: "id", value: ids.joined(separator: ",")),
            URLQueryItem(name: "country", value: country)
        ]
        guard let url = components.url, isAllowedLookupURL(url) else { return nil }
        return url
    }

    static func lookupURLs(forCatalogIDs rawIDs: [String], country: String = defaultCountry) -> [URL] {
        let ids = normalizedBatchCatalogIDs(rawIDs)
        guard !ids.isEmpty else { return [] }
        var urls: [URL] = []
        urls.reserveCapacity((ids.count + maxBatchLookupIDs - 1) / maxBatchLookupIDs)
        var index = 0
        while index < ids.count {
            let end = min(index + maxBatchLookupIDs, ids.count)
            let chunk = Array(ids[index..<end])
            if let url = lookupURL(forCatalogIDs: chunk, country: country) {
                urls.append(url)
            }
            index = end
        }
        return urls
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
        var sawCountry = false
        for item in items {
            switch item.name {
            case "id":
                guard !sawID,
                      let value = item.value,
                      validatedBatchIDList(value) != nil else {
                    return false
                }
                sawID = true
            case "country":
                guard !sawCountry,
                      let value = item.value, value.count == 2,
                      value.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return false }
                sawCountry = true
            default:
                return false
            }
        }
        return sawID && sawCountry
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
    static func selectArtworkURL(fromResult result: [String: Any], preferLarge: Bool = true) -> URL? {
        for key in ["artworkUrl100", "artworkUrl60"] {
            guard let url = validateArtworkURL(result[key] as? String) else { continue }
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

    /// Backwards-compatible first-result selection.
    static func selectArtworkURL(from lookupJSON: Data, preferLarge: Bool = true) -> URL? {
        guard let root = try? JSONSerialization.jsonObject(with: lookupJSON) as? [String: Any],
              let results = root["results"] as? [[String: Any]],
              let first = results.first else {
            return nil
        }
        return selectArtworkURL(fromResult: first, preferLarge: preferLarge)
    }

    private static func validatedCatalogID(fromJSONValue value: Any?) -> String? {
        if let string = value as? String {
            return validatedCatalogID(string)
        }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let type = String(cString: number.objCType)
        if type == "d" || type == "f" {
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite, doubleValue >= 1, doubleValue.rounded() == doubleValue else { return nil }
            if doubleValue <= Double(Int64.max) {
                return validatedCatalogID(String(Int64(doubleValue)))
            }
            return validatedCatalogID(String(format: "%.0f", doubleValue))
        }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite, doubleValue >= 1, doubleValue.rounded() == doubleValue else { return nil }
        return validatedCatalogID(number.stringValue)
    }

    /// Maps every valid numeric id in a lookup response to the selected artwork URL.
    static func selectArtworkURLs(from lookupJSON: Data, preferLarge: Bool = true) -> [String: URL] {
        guard let root = try? JSONSerialization.jsonObject(with: lookupJSON) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else {
            return [:]
        }
        var mapping: [String: URL] = [:]
        for result in results {
            guard let url = selectArtworkURL(fromResult: result, preferLarge: preferLarge) else { continue }
            for key in ["trackId", "collectionId", "artistId"] {
                guard let id = validatedCatalogID(fromJSONValue: result[key]) else { continue }
                if mapping[id] == nil {
                    mapping[id] = url
                }
            }
        }
        return mapping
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

    /// Returns cached image (memory or private disk) or fetches via Apple iTunes Lookup.
    /// Deduplicates concurrent requests for the same catalog ID and cancels only when
    /// all callers for that ID have cancelled.
    func image(forCatalogID rawID: String?, allowNetwork: Bool = true, priority: Int = Int.max / 2) async -> NSImage? {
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
                return await self.performSerializedFetch(catalogID: id, keyHash: keyHash, priority: priority)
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
        releaseWaiter(for: id, token: token, waiterID: waiterID, cancelled: Task.isCancelled)

        guard !Task.isCancelled, let data, let image = Self.decodeImage(data) else { return nil }
        memoryCache.set(keyHash, image: image, cost: Self.imageCost(image, byteCount: data.count))
        return image
    }

    /// Batch cached-or-remote image lookup, chunked into validated multi-ID lookups.
    func images(
        forCatalogIDs rawIDs: [String],
        allowNetwork: Bool = true,
        priority: Int = Int.max / 2
    ) async -> [String: NSImage] {
        let ids = Self.normalizedBatchCatalogIDs(rawIDs)
        guard !ids.isEmpty else { return [:] }

        var result: [String: NSImage] = [:]
        var uncached: [(id: String, keyHash: String)] = []

        for id in ids {
            guard let keyHash = ArtworkKeyHasher.catalogID(id) else { continue }
            if let cached = memoryCache.get(keyHash) {
                result[id] = cached
                continue
            }
            if let diskData = readDiskImage(hash: keyHash), let image = Self.decodeImage(diskData) {
                memoryCache.set(keyHash, image: image, cost: Self.imageCost(image, byteCount: diskData.count))
                result[id] = image
                continue
            }
            uncached.append((id, keyHash))
        }

        guard allowNetwork, !uncached.isEmpty else { return result }
        if Task.isCancelled { return result }
        loadMissCacheIfNeeded()
        let now = clock().timeIntervalSince1970
        var pending: [(id: String, keyHash: String)] = []
        for item in uncached {
            if Task.isCancelled { return result }
            if let expiry = missCache.expiresAt[item.keyHash], expiry > now { continue }
            pending.append(item)
        }
        guard !pending.isEmpty else { return result }

        // Create one chunk task per group of up to maxBatchLookupIDs not already
        // in flight, then derive per-ID tasks and register them before awaiting.
        var created: [String: SharedFetch] = [:]
        var index = 0
        while index < pending.count {
            var chunk: [(id: String, keyHash: String)] = []
            while index < pending.count && chunk.count < Self.maxBatchLookupIDs {
                let item = pending[index]
                index += 1
                if inFlight[item.id] == nil {
                    chunk.append(item)
                }
            }
            guard !chunk.isEmpty else { continue }
            nextFetchToken &+= 1
            let token = nextFetchToken
            let chunkIDs = chunk.map(\.id)
            let chunkTask = Task<[String: Data], Never> { [weak self] in
                guard let self else { return [:] }
                return await self.performBatchedFetchChunk(ids: chunkIDs, priority: priority)
            }
            let group = FetchChunkGroup(token: token, task: chunkTask, ids: chunkIDs)
            for item in chunk {
                let id = item.id
                let derivedTask = Task<Data?, Never> {
                    await chunkTask.value[id]
                }
                let shared = SharedFetch(token: token, task: derivedTask, group: group)
                inFlight[id] = shared
                created[id] = shared
            }
        }

        var awaitItems: [(id: String, keyHash: String, shared: SharedFetch, waiterID: UUID)] = []
        awaitItems.reserveCapacity(pending.count)
        for item in pending {
            guard let shared = created[item.id] ?? inFlight[item.id] else { continue }
            let waiterID = UUID()
            shared.waiters.insert(waiterID)
            awaitItems.append((item.id, item.keyHash, shared, waiterID))
        }

        for item in awaitItems {
            if Task.isCancelled {
                releaseWaiter(for: item.id, token: item.shared.token, waiterID: item.waiterID, cancelled: true)
                continue
            }
            let id = item.id
            let token = item.shared.token
            let waiterID = item.waiterID
            let shared = item.shared
            let data: Data? = await withTaskCancellationHandler {
                await shared.task.value
            } onCancel: {
                Task { await self.releaseWaiter(for: id, token: token, waiterID: waiterID, cancelled: true) }
            }
            releaseWaiter(for: id, token: token, waiterID: waiterID, cancelled: Task.isCancelled)
            if Task.isCancelled { continue }
            guard let data, let image = Self.decodeImage(data) else { continue }
            memoryCache.set(item.keyHash, image: image, cost: Self.imageCost(image, byteCount: data.count))
            result[id] = image
        }
        return result
    }

    @discardableResult
    func prefetch(catalogIDs rawIDs: [String], priority: Int = Int.max / 2) async -> Int {
        let images = await images(forCatalogIDs: rawIDs, allowNetwork: true, priority: priority)
        return images.count
    }

    private func releaseWaiter(for id: String, token: UInt64, waiterID: UUID, cancelled: Bool) {
        guard let shared = inFlight[id], shared.token == token else { return }
        guard shared.waiters.remove(waiterID) != nil else { return }
        if shared.waiters.isEmpty {
            if cancelled { shared.task.cancel() }
            inFlight.removeValue(forKey: id)
            shared.group?.markInactive(id)
        }
    }

    // MARK: Serialized rate-limited fetch

    private func acquireQueueSlot(priority: Int) async -> Bool {
        guard isQueueBusy else {
            isQueueBusy = true
            return !Task.isCancelled
        }
        nextQueueSeq &+= 1
        let seq = nextQueueSeq
        await withCheckedContinuation { continuation in
            queueWaiters.append((priority: priority, seq: seq, continuation: continuation))
        }
        return !Task.isCancelled
    }

    private func releaseQueueSlot() {
        if queueWaiters.isEmpty {
            isQueueBusy = false
        } else {
            var bestIndex = 0
            for index in 1..<queueWaiters.count {
                let candidate = queueWaiters[index]
                let best = queueWaiters[bestIndex]
                if candidate.priority < best.priority
                    || (candidate.priority == best.priority && candidate.seq < best.seq) {
                    bestIndex = index
                }
            }
            let next = queueWaiters.remove(at: bestIndex)
            next.continuation.resume()
        }
    }

    private func performSerializedFetch(catalogID id: String, keyHash: String, priority: Int) async -> Data? {
        guard await acquireQueueSlot(priority: priority) else {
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

    private func performBatchedFetchChunk(ids: [String], priority: Int) async -> [String: Data] {
        var results: [String: Data] = [:]
        guard !ids.isEmpty else { return results }

        guard await acquireQueueSlot(priority: priority) else {
            releaseQueueSlot()
            return results
        }
        defer { releaseQueueSlot() }
        guard !Task.isCancelled else { return results }

        // Re-check disk and miss cache after waiting in queue, returning disk hits.
        loadMissCacheIfNeeded()
        let now = clock()
        let nowEpoch = now.timeIntervalSince1970
        var pending: [(id: String, keyHash: String)] = []
        pending.reserveCapacity(ids.count)
        for id in ids {
            guard let keyHash = ArtworkKeyHasher.catalogID(id) else { continue }
            if let diskData = readDiskImage(hash: keyHash) {
                results[id] = diskData
                continue
            }
            if let expiry = missCache.expiresAt[keyHash], expiry > nowEpoch {
                continue
            }
            pending.append((id, keyHash))
        }
        guard !pending.isEmpty else { return results }
        guard !Task.isCancelled else { return results }

        // Enforce backoff and minimum request interval.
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
                return results
            }
        }
        guard !Task.isCancelled else { return results }
        guard let lookupURL = Self.lookupURL(forCatalogIDs: pending.map(\.id), country: country) else {
            return results
        }

        lastRequestDate = clock()
        let lookupResponse: (data: Data, statusCode: Int, retryAfterSeconds: TimeInterval?)
        do {
            lookupResponse = try await transport.fetch(url: lookupURL)
        } catch {
            if !Task.isCancelled {
                for item in pending {
                    recordMiss(hash: item.keyHash, ttl: Self.transientErrorTTL)
                }
            }
            return results
        }
        guard !Task.isCancelled else { return results }

        if lookupResponse.statusCode == 429 || lookupResponse.statusCode == 503 {
            let delay = lookupResponse.retryAfterSeconds ?? max(minInterval, 5.0)
            backoffUntil = clock().addingTimeInterval(delay)
            for item in pending {
                recordMiss(hash: item.keyHash, ttl: Self.transientErrorTTL)
            }
            return results
        }
        guard (200...299).contains(lookupResponse.statusCode) else {
            for item in pending {
                recordMiss(hash: item.keyHash, ttl: Self.notFoundTTL)
            }
            return results
        }

        let artworkURLs = Self.selectArtworkURLs(from: lookupResponse.data, preferLarge: true)
        for (index, item) in pending.enumerated() {
            guard !Task.isCancelled else { break }
            guard let imageURL = artworkURLs[item.id] else {
                recordMiss(hash: item.keyHash, ttl: Self.notFoundTTL)
                continue
            }
            let imageResponse: (data: Data, statusCode: Int, retryAfterSeconds: TimeInterval?)
            do {
                imageResponse = try await transport.fetch(url: imageURL)
            } catch {
                if Task.isCancelled { break }
                recordMiss(hash: item.keyHash, ttl: Self.transientErrorTTL)
                continue
            }
            guard !Task.isCancelled else { break }
            if imageResponse.statusCode == 429 || imageResponse.statusCode == 503 {
                let delay = imageResponse.retryAfterSeconds ?? max(minInterval, 5.0)
                backoffUntil = clock().addingTimeInterval(delay)
                for remaining in pending[index...] {
                    recordMiss(hash: remaining.keyHash, ttl: Self.transientErrorTTL)
                }
                break
            }
            guard (200...299).contains(imageResponse.statusCode),
                  imageResponse.data.count <= Self.maxArtworkBytes,
                  Self.decodeImage(imageResponse.data) != nil else {
                recordMiss(hash: item.keyHash, ttl: Self.notFoundTTL)
                continue
            }
            writeDiskImage(hash: item.keyHash, data: imageResponse.data)
            clearMiss(hash: item.keyHash)
            results[item.id] = imageResponse.data
        }
        return results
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

    private func validImageFilename(hash: String) -> String? {
        guard hash.count == 64,
              hash.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else {
            return nil
        }
        return "\(hash).img"
    }

    private func imageFileURL(hash: String) -> URL? {
        guard let cacheDirectory, let filename = validImageFilename(hash: hash) else { return nil }
        return cacheDirectory.appendingPathComponent(filename, isDirectory: false)
    }

    private func imageFileURL(hash: String, in directory: URL) -> URL? {
        guard let filename = validImageFilename(hash: hash) else { return nil }
        return directory.appendingPathComponent(filename, isDirectory: false)
    }

    private func missCacheURL() -> URL? {
        cacheDirectory?.appendingPathComponent("misses.json", isDirectory: false)
    }

    private func readDiskImage(hash: String) -> Data? {
        guard validImageFilename(hash: hash) != nil else { return nil }
        if let cacheDirectory, let url = imageFileURL(hash: hash, in: cacheDirectory) {
            if let data = try? Data(contentsOf: url) {
                guard data.count <= Self.maxArtworkBytes else { return nil }
                try? FileManager.default.setAttributes(
                    [.modificationDate: clock()],
                    ofItemAtPath: url.path
                )
                return data
            }
        }
        for directory in fallbackCacheDirectories {
            guard let url = imageFileURL(hash: hash, in: directory),
                  let data = try? Data(contentsOf: url),
                  data.count <= Self.maxArtworkBytes else { continue }
            return data
        }
        return nil
    }

    private func writePrivateData(_ data: Data, to url: URL) {
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: clock()],
            ofItemAtPath: url.path
        )
    }

    private func writeDiskImage(hash: String, data: Data) {
        guard ensureCacheDirectory() != nil,
              let url = imageFileURL(hash: hash) else { return }
        writePrivateData(data, to: url)
        evictDiskIfNeeded()
    }

    private func evictDiskIfNeeded() {
        guard let cacheDirectory else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let images: [(url: URL, date: Date, size: Int)] = entries.compactMap { url in
            guard url.pathExtension == "img" else { return nil }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let date = values?.contentModificationDate ?? .distantPast
            let size = max(0, values?.fileSize ?? 0)
            return (url, date, size)
        }
        let byteLimit = maxDiskBytesProvider().map { max(0, $0) }
        var totalBytes = 0
        for image in images {
            let (sum, overflow) = totalBytes.addingReportingOverflow(image.size)
            totalBytes = overflow ? Int.max : sum
        }
        var count = images.count
        func needsEviction() -> Bool {
            if count > maxDiskEntries { return true }
            guard let byteLimit else { return false }
            if byteLimit == 0 { return count > 0 }
            return totalBytes > byteLimit
        }
        guard needsEviction() else { return }
        let sorted = images.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }
        for image in sorted {
            guard needsEviction() else { break }
            try? fm.removeItem(at: image.url)
            count -= 1
            totalBytes = max(0, totalBytes - image.size)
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
        writePrivateData(data, to: url)
    }
}
