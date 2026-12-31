import Foundation


enum MusicDetailLoadResult: Sendable {
    case loaded(MusicDetailIndex)
    case stale
    case cancelled
    /// The detached index build finished without producing an index and the
    /// caller was not cancelled. Distinct from `.stale` (superseded by a newer
    /// snapshot) so user-initiated opens can surface an unavailable page
    /// instead of silently doing nothing.
    case failed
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
    let sourcePath: String?
    let dashboardEndDateISO: String
    let database: MusicDetailFileStamp?
    /// First shown day, so toggling the subscription scope never reuses an index.
    let allTimeStartDayNumber: Int

    init(store: DashboardStore, path: String?) {
        allTimeStartDayNumber = store.allTimeStartDayNumber
        let resolved = path ?? store.sourcePath
        sourcePath = resolved
        dashboardEndDateISO = store.endDate.isoString
        database = MusicDetailFileStamp(path: ListeningDatabaseLocation.url(beside: resolved)?.path)
    }
}

private enum MusicDetailFileLoader {
    static func loadSongs(at databaseURL: URL?) -> (SongsArchive?, MusicSourceStatus) {
        guard let databaseURL else { return (nil, .missing) }
        do {
            if let songs = try SongsDatabaseReader.read(databaseURL) {
                return (songs, .available)
            }
            return (nil, .missing)
        } catch {
            return (nil, .invalid)
        }
    }

    static func loadDays(at databaseURL: URL?) -> (DayDetailArchive?, MusicSourceStatus) {
        guard let databaseURL else { return (nil, .missing) }
        do {
            if let days = try DayDetailDatabaseReader.readAll(at: databaseURL) {
                return (days, .available)
            }
            return (nil, .missing)
        } catch {
            return (nil, .invalid)
        }
    }
}

/// Coalescing, bounded loader that builds one `MusicDetailIndex` off the main
/// actor per source snapshot. Atomic database replacement changes the snapshot
/// key and never caches or returns a stale build.
actor MusicDetailIndexCache {
    static let shared = MusicDetailIndexCache()

    private var cachedKey: MusicDetailSnapshotKey?
    private var cachedIndex: MusicDetailIndex?
    private var inFlight: [MusicDetailSnapshotKey: Task<MusicDetailIndex?, Never>] = [:]
    private var decodesStarted = 0
    private var activeWaiters = 0
    private var decodeStartHook: (@Sendable () async -> Void)?
    private var cacheEpoch = 0

    /// Opaque identity of the data a load would build from; changes on re-import,
    /// a new end date, or anything else folded into the snapshot key.
    nonisolated static func snapshotKey(store: DashboardStore, beside path: String? = nil) -> AnyHashable {
        AnyHashable(MusicDetailSnapshotKey(store: store, path: path))
    }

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
    func activeWaiterCount() -> Int { activeWaiters }

    /// Test-only synchronization point invoked on the detached build task before
    /// it reads the snapshot. Production leaves this nil.
    func setDecodeStartHookForTesting(_ hook: (@Sendable () async -> Void)?) {
        decodeStartHook = hook
    }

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
        let databaseURL = ListeningDatabaseLocation.url(beside: resolvedPath)
        let epoch = cacheEpoch
        let decodeStartHook = self.decodeStartHook
        decodesStarted += 1
        // Background preloads keep their low priority; any waiter that joins
        // from a higher-priority task escalates the build.
        let callerPriority = Task.currentPriority
        let buildPriority: TaskPriority = (callerPriority == .utility || callerPriority == .background)
            ? callerPriority : .userInitiated
        let task = Task.detached(priority: buildPriority) { () -> MusicDetailIndex? in
            if Task.isCancelled { return nil }
            if let decodeStartHook { await decodeStartHook() }
            if Task.isCancelled { return nil }
            let songsResult = MusicDetailFileLoader.loadSongs(at: databaseURL)
            if Task.isCancelled { return nil }
            let daysResult = MusicDetailFileLoader.loadDays(at: databaseURL)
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

    private func awaitShared(
        _ task: Task<MusicDetailIndex?, Never>,
        key: MusicDetailSnapshotKey,
        epoch: Int,
        store: DashboardStore,
        path: String?,
        attempt: Int
    ) async -> MusicDetailLoadResult {
        activeWaiters += 1
        defer { activeWaiters -= 1 }
        let built = await task.value
        if inFlight[key] == task { inFlight.removeValue(forKey: key) }
        guard let built else {
            // A nil build that was not caller cancellation is a load failure,
            // not a superseded (stale) result.
            return Task.isCancelled ? .cancelled : .failed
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
