import Foundation

// MARK: - Snapshot identity

/// Identity of one on-disk `days.json` snapshot. Includes the file's device
/// and inode numbers so an atomic write-and-rename replacement invalidates the
/// cache even when byte size and modification timestamp happen to match.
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
    /// Parsed archive plus the exact snapshot it was decoded from.
    case loaded(DayDetailArchive, DayDetailSnapshotIdentity)
    /// No sibling `days.json` exists at the requested path.
    case missing
    /// File exists but could not be read as valid v1 `days.json`.
    case invalid
    /// The file changed while it was being decoded; the stale archive was not cached.
    case stale
    /// The awaiting task was cancelled before starting.
    case cancelled
}

// MARK: - Bounded, coalescing load cache

/// Lazily decodes `days.json` off the main actor on first drill-down and reuses
/// the validated archive across repeated drill-downs while the file snapshot
/// is unchanged.
///
/// - Duplicate concurrent loads of the same snapshot share one detached decode.
/// - Cached snapshots are bounded (LRU by path); default keeps two snapshots.
/// - A file replacement invalidates the previous snapshot and never lets an
///   in-flight decode overwrite or populate the cache for the newer snapshot.
actor DayDetailLoadCache {
    static let shared = DayDetailLoadCache()

    private struct Entry {
        let identity: DayDetailSnapshotIdentity
        let archive: DayDetailArchive
        var lastUsed: UInt64
    }

    private struct InFlightTask {
        let token: UInt64
        let task: Task<DayDetailLoadResult, Never>
    }

    private var entries: [String: Entry] = [:]
    private var inFlight: [DayDetailSnapshotIdentity: InFlightTask] = [:]
    private var nextInFlightToken: UInt64 = 0
    private var useClock: UInt64 = 0
    private var decodesStarted = 0
    private var generation: UInt64 = 0

    let maxSnapshots: Int
    private let decoder: @Sendable (Data) -> DayDetailArchive?

    init(
        maxSnapshots: Int = 2,
        decoder: @escaping @Sendable (Data) -> DayDetailArchive? = DayDetailArchive.decode
    ) {
        self.maxSnapshots = max(1, maxSnapshots)
        self.decoder = decoder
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

    /// Loads `days.json` beside `dashboard.json` (nil or non-dashboard paths
    /// report `.missing`, matching `DayDetailArchive.siblingURL`).
    func load(beside dashboardPath: String?) async -> DayDetailLoadResult {
        guard let fileURL = DayDetailArchive.siblingURL(beside: dashboardPath) else {
            return .missing
        }
        return await load(fileURL: fileURL)
    }

    func load(fileURL: URL) async -> DayDetailLoadResult {
        if Task.isCancelled { return .cancelled }
        let requestGeneration = generation

        guard let identity = DayDetailSnapshotIdentity(fileURL: fileURL) else {
            entries.removeValue(forKey: fileURL.path)
            return .missing
        }

        if var entry = entries[fileURL.path], entry.identity == identity {
            useClock &+= 1
            entry.lastUsed = useClock
            entries[fileURL.path] = entry
            return .loaded(entry.archive, identity)
        }

        // Any previously cached archive for this path is from another snapshot.
        entries.removeValue(forKey: fileURL.path)

        let key = identity
        if let existing = inFlight[key] {
            let result = await existing.task.value
            return finish(result, fileURL: fileURL, identity: identity, requestGeneration: requestGeneration)
        }

        decodesStarted += 1
        let decoder = self.decoder
        let task = Task.detached(priority: .userInitiated) { () -> DayDetailLoadResult in
            if Task.isCancelled { return .cancelled }
            guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                return .invalid
            }
            if Task.isCancelled { return .cancelled }
            guard let archive = decoder(data) else { return .invalid }
            if Task.isCancelled { return .cancelled }
            return .loaded(archive, identity)
        }
        nextInFlightToken &+= 1
        let token = nextInFlightToken
        inFlight[key] = InFlightTask(token: token, task: task)
        let result = await task.value
        // Only the matching task may remove itself; a stale completion left
        // over from before clear() must not drop a newer in-flight task.
        if inFlight[key]?.token == token {
            inFlight.removeValue(forKey: key)
        }
        return finish(result, fileURL: fileURL, identity: identity, requestGeneration: requestGeneration)
    }

    private func finish(
        _ result: DayDetailLoadResult,
        fileURL: URL,
        identity: DayDetailSnapshotIdentity,
        requestGeneration: UInt64
    ) -> DayDetailLoadResult {
        if Task.isCancelled || generation != requestGeneration {
            return .cancelled
        }
        switch result {
        case .loaded(let archive, let loadedIdentity):
            // If the file was replaced mid-decode, never cache or surface the
            // old snapshot as current.
            guard let current = DayDetailSnapshotIdentity(fileURL: fileURL),
                  current == loadedIdentity else {
                if entries[fileURL.path]?.identity == loadedIdentity {
                    entries.removeValue(forKey: fileURL.path)
                }
                return .stale
            }
            useClock &+= 1
            entries[fileURL.path] = Entry(identity: loadedIdentity, archive: archive, lastUsed: useClock)
            evictIfNeeded()
            return .loaded(archive, loadedIdentity)
        case .missing, .invalid, .stale, .cancelled:
            if entries[fileURL.path]?.identity == identity {
                entries.removeValue(forKey: fileURL.path)
            }
            return result
        }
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
        entries[path]?.identity
    }

    func decodeStartCount() -> Int {
        decodesStarted
    }
}
