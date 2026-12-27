import Foundation

// MARK: - Snapshot identity

/// Identity of one on-disk DuckDB snapshot. Includes the file's device and
/// inode numbers so an atomic write-and-rename replacement invalidates cached
/// day results even when byte size and modification timestamp happen to match.
struct DayDetailSnapshotIdentity: Hashable, Sendable {
    let path: String
    let device: UInt64
    let inode: UInt64
    let byteSize: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    init?(fileURL: URL) {
        var info = stat()
        guard stat(fileURL.path, &info) == 0 else { return nil }
        path = fileURL.path
        device = UInt64(info.st_dev)
        inode = UInt64(info.st_ino)
        byteSize = Int64(info.st_size)
        modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
    }
}

enum DayDetailLoadResult: Sendable, Equatable {
    /// Day-detail rows and coverage plus the exact database snapshot they came from.
    case loaded(DayDetailDatabaseDay, DayDetailSnapshotIdentity)
    /// No database or no `day_detail` capability at the requested path.
    case missing
    /// Database exists but the day-detail query could not be read as valid schema version 1.
    case invalid
    /// The database changed while it was being queried; stale rows were not cached.
    case stale
    /// The awaiting task was cancelled before starting.
    case cancelled
}

// MARK: - Bounded, coalescing on-demand day cache

/// Queries only the selected day's rows from the cached read-only DuckDB handle
/// and reuses them across repeated drill-downs while the database snapshot is
/// unchanged. Duplicate concurrent loads share one detached query.
actor DayDetailLoadCache {
    static let shared = DayDetailLoadCache()

    private struct CacheKey: Hashable {
        let identity: DayDetailSnapshotIdentity
        let isoDay: String
    }

    private struct Entry {
        let key: CacheKey
        let day: DayDetailDatabaseDay
        var lastUsed: UInt64
    }

    private struct InFlightTask {
        let token: UInt64
        let task: Task<DayDetailLoadResult, Never>
    }

    private var entries: [CacheKey: Entry] = [:]
    private var inFlight: [CacheKey: InFlightTask] = [:]
    private var nextInFlightToken: UInt64 = 0
    private var useClock: UInt64 = 0
    private var queriesStarted = 0
    private var generation: UInt64 = 0

    let maxSnapshots: Int
    private let reader: @Sendable (URL, String) throws -> DayDetailDatabaseDay?

    init(
        maxSnapshots: Int = 2,
        reader: @escaping @Sendable (URL, String) throws -> DayDetailDatabaseDay? = {
            try DayDetailDatabaseReader.readDay(at: $0, isoDay: $1)
        }
    ) {
        self.maxSnapshots = max(1, maxSnapshots)
        self.reader = reader
    }

    func clear() {
        generation &+= 1
        let tasks = inFlight.values.map(\.task)
        inFlight.removeAll(keepingCapacity: false)
        entries.removeAll(keepingCapacity: false)
        for task in tasks {
            task.cancel()
        }
    }

    /// Resolves a direct `listening.duckdb` URL or legacy sibling database path.
    func load(isoDay: String, beside sourcePath: String?) async -> DayDetailLoadResult {
        guard let fileURL = ListeningDatabaseLocation.url(beside: sourcePath) else {
            return .missing
        }
        return await load(isoDay: isoDay, at: fileURL)
    }

    func load(isoDay: String, at fileURL: URL) async -> DayDetailLoadResult {
        if Task.isCancelled { return .cancelled }
        let requestGeneration = generation

        guard let identity = DayDetailSnapshotIdentity(fileURL: fileURL) else {
            removeEntries(forPath: fileURL.path)
            return .missing
        }

        let key = CacheKey(identity: identity, isoDay: isoDay)
        if var entry = entries[key] {
            useClock &+= 1
            entry.lastUsed = useClock
            entries[key] = entry
            return .loaded(entry.day, identity)
        }

        // Drop rows cached from a previous snapshot of the same database path.
        entries = entries.filter { cacheKey, _ in
            cacheKey.identity.path != fileURL.path || cacheKey.identity == identity
        }

        if let existing = inFlight[key] {
            let result = await existing.task.value
            return finish(result, fileURL: fileURL, key: key, requestGeneration: requestGeneration)
        }

        queriesStarted += 1
        let reader = self.reader
        let isoDay = isoDay
        let task = Task.detached(priority: .userInitiated) { () -> DayDetailLoadResult in
            if Task.isCancelled { return .cancelled }
            do {
                guard let day = try reader(fileURL, isoDay) else { return .missing }
                if Task.isCancelled { return .cancelled }
                return .loaded(day, identity)
            } catch {
                return Task.isCancelled ? .cancelled : .invalid
            }
        }
        nextInFlightToken &+= 1
        let token = nextInFlightToken
        inFlight[key] = InFlightTask(token: token, task: task)
        let result = await task.value
        if inFlight[key]?.token == token {
            inFlight.removeValue(forKey: key)
        }
        return finish(result, fileURL: fileURL, key: key, requestGeneration: requestGeneration)
    }

    private func finish(
        _ result: DayDetailLoadResult,
        fileURL: URL,
        key: CacheKey,
        requestGeneration: UInt64
    ) -> DayDetailLoadResult {
        if Task.isCancelled || generation != requestGeneration {
            return .cancelled
        }
        switch result {
        case .loaded(let day, let loadedIdentity):
            guard let current = DayDetailSnapshotIdentity(fileURL: fileURL),
                  current == loadedIdentity else {
                entries.removeValue(forKey: key)
                return .stale
            }
            useClock &+= 1
            entries[key] = Entry(key: key, day: day, lastUsed: useClock)
            evictIfNeeded()
            return .loaded(day, loadedIdentity)
        case .missing, .invalid, .stale, .cancelled:
            entries.removeValue(forKey: key)
            return result
        }
    }

    private func removeEntries(forPath path: String) {
        entries = entries.filter { $0.key.identity.path != path }
    }

    private func evictIfNeeded() {
        while entries.count > maxSnapshots {
            guard let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) else { break }
            entries.removeValue(forKey: oldest.key)
        }
    }

    // MARK: Test introspection

    func cachedSnapshotCount() -> Int {
        entries.count
    }

    func cachedIdentity(forPath path: String) -> DayDetailSnapshotIdentity? {
        entries.values.first { $0.key.identity.path == path }?.key.identity
    }

    func cachedIdentity(forPath path: String, isoDay: String) -> DayDetailSnapshotIdentity? {
        entries.first { $0.key.identity.path == path && $0.key.isoDay == isoDay }?.key.identity
    }

    func decodeStartCount() -> Int {
        queriesStarted
    }
}
