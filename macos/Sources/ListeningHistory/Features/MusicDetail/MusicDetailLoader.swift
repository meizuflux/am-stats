import Foundation

// MARK: - Snapshot-aware async loader

enum MusicDetailLoadResult: Sendable {
    case loaded(MusicDetailIndex)
    case stale
    case cancelled
}

struct MusicDetailFileStamp: Hashable, Sendable {
    let path: String
    let device: UInt64
    let inode: UInt64
    let byteSize: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    init?(path: String?) {
        guard let path else { return nil }
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        self.path = path
        self.device = UInt64(info.st_dev)
        self.inode = UInt64(info.st_ino)
        self.byteSize = Int64(info.st_size)
        self.modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        self.modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
    }
}

private struct MusicDetailSnapshotKey: Hashable, Sendable {
    let dashboardPath: String?
    let dashboardEndDateISO: String
    let dashboard: MusicDetailFileStamp?
    let songs: MusicDetailFileStamp?
    let songDatabase: MusicDetailFileStamp?
    let days: MusicDetailFileStamp?

    init(store: DashboardStore, path: String?) {
        let resolved = path ?? store.sourcePath
        dashboardPath = resolved
        songDatabase = MusicDetailFileStamp(path: ListeningDatabaseLocation.url(beside: resolved)?.path)
        dashboardEndDateISO = store.endDate.isoString
        if let resolved, URL(fileURLWithPath: resolved).lastPathComponent == "dashboard.json" {
            dashboard = MusicDetailFileStamp(path: resolved)
            songs = MusicDetailFileStamp(path: SongsArchive.siblingURL(beside: resolved)?.path)
            days = MusicDetailFileStamp(path: DayDetailArchive.siblingURL(beside: resolved)?.path)
        } else {
            dashboard = nil
            songs = nil
            days = nil
        }
    }
}

private enum MusicDetailFileLoader {
    static func loadSongs(at url: URL?, database: MusicDetailFileStamp?) -> (SongsArchive?, MusicSourceStatus) {
        if let database {
            do {
                if let songs = try SongsDatabaseReader.read(URL(fileURLWithPath: database.path)) {
                    return (songs, .available)
                }
            } catch { return (nil, .invalid) }
        }
        guard let url else { return (nil, .missing) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return (nil, .missing)
        }
        guard !isDirectory.boolValue,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let raw = try? JSONDecoder().decode(SongsArchive.self, from: data),
              let normalized = SongsArchive.normalized(raw, checkCancellation: true),
              HandoffContract.throughCompatibleWithDashboard(normalized.through, inDirectoryOf: url) else {
            return (nil, .invalid)
        }
        return (normalized, .available)
    }

    static func loadDays(at url: URL?) -> (DayDetailArchive?, MusicSourceStatus) {
        guard let url else { return (nil, .missing) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return (nil, .missing)
        }
        guard !isDirectory.boolValue,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let archive = DayDetailArchive.decode(data),
              Self.daysThroughCompatible(archive, inDirectoryOf: url) else {
            return (nil, .invalid)
        }
        return (archive, .available)
    }

    private static func daysThroughCompatible(_ archive: DayDetailArchive, inDirectoryOf url: URL) -> Bool {
        let through = archive.days.keys.max()
        guard let through, !through.isEmpty else { return true }
        return HandoffContract.throughCompatibleWithDashboard(through, inDirectoryOf: url)
    }
}

/// Coalescing, bounded loader that builds one `MusicDetailIndex` off the main
/// actor per source snapshot. Atomic file replacement changes the snapshot key
/// and never caches or returns a stale build.
actor MusicDetailIndexCache {
    static let shared = MusicDetailIndexCache()

    private var cachedKey: MusicDetailSnapshotKey?
    private var cachedIndex: MusicDetailIndex?
    private var inFlight: [MusicDetailSnapshotKey: Task<MusicDetailIndex?, Never>] = [:]
    private var decodesStarted = 0
    private var cacheEpoch = 0

    func clear() {
        cacheEpoch &+= 1
        cachedKey = nil
        cachedIndex = nil
        let tasks = Array(inFlight.values)
        inFlight.removeAll()
        for task in tasks { task.cancel() }
    }

    func cachedEntryCount() -> Int { cachedIndex == nil ? 0 : 1 }
    func decodeStartCount() -> Int { decodesStarted }

    func load(store: DashboardStore, beside path: String? = nil) async -> MusicDetailLoadResult {
        await load(store: store, beside: path, attempt: 0)
    }

    private func load(store: DashboardStore, beside path: String?, attempt: Int) async -> MusicDetailLoadResult {
        if Task.isCancelled { return .cancelled }
        let key = MusicDetailSnapshotKey(store: store, path: path)
        if key == cachedKey, let cachedIndex {
            return .loaded(cachedIndex)
        }
        if let existing = inFlight[key] {
            return await awaitShared(existing, key: key, epoch: cacheEpoch, store: store, path: path, attempt: attempt)
        }

        let resolvedPath = path ?? store.sourcePath
        let songsURL = resolvedPath.flatMap { SongsArchive.siblingURL(beside: $0) }
        let daysURL = resolvedPath.flatMap { DayDetailArchive.siblingURL(beside: $0) }
        let epoch = cacheEpoch
        decodesStarted += 1
        let task = Task.detached(priority: .userInitiated) { () -> MusicDetailIndex? in
            if Task.isCancelled { return nil }
            let songsResult = MusicDetailFileLoader.loadSongs(at: songsURL, database: key.songDatabase)
            if Task.isCancelled { return nil }
            let daysResult = MusicDetailFileLoader.loadDays(at: daysURL)
            if Task.isCancelled { return nil }
            let index = MusicDetailIndex(
                store: store,
                songs: songsResult.0,
                days: daysResult.0,
                songsStatus: songsResult.1,
                daysStatus: daysResult.1
            )
            return Task.isCancelled ? nil : index
        }
        inFlight[key] = task
        return await awaitShared(task, key: key, epoch: epoch, store: store, path: path, attempt: attempt)
    }

    /// Waits for a shared build without cancelling it when one waiter goes away:
    /// other callers may still need the same snapshot. The result is cached when
    /// the snapshot is still current, even if this waiter was cancelled.
    private func awaitShared(
        _ task: Task<MusicDetailIndex?, Never>,
        key: MusicDetailSnapshotKey,
        epoch: Int,
        store: DashboardStore,
        path: String?,
        attempt: Int
    ) async -> MusicDetailLoadResult {
        let built = await task.value
        if inFlight[key] == task { inFlight.removeValue(forKey: key) }
        guard let built else {
            return Task.isCancelled ? .cancelled : .stale
        }
        guard epoch == cacheEpoch else {
            return Task.isCancelled ? .cancelled : .stale
        }
        let currentKey = MusicDetailSnapshotKey(store: store, path: path)
        guard currentKey == key else {
            if Task.isCancelled { return .cancelled }
            if attempt < 2 {
                return await load(store: store, beside: path, attempt: attempt + 1)
            }
            return .stale
        }
        cachedKey = key
        cachedIndex = built
        if Task.isCancelled { return .cancelled }
        return .loaded(built)
    }
}
