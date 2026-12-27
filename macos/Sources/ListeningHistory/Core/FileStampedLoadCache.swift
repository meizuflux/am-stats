import Foundation

// MARK: - Shared file-stamped handoff cache

/// File identity stamp used to invalidate sibling handoff caches when a file is
/// replaced, truncated, or removed. Includes the inode so atomic replacement
/// with an identical byte size and modification date still invalidates.
struct HandoffFileStamp: Equatable, Sendable {
    let path: String
    let modifiedAt: Date?
    let fileSize: UInt64?
    let fileNumber: UInt64?

    init?(fileURL: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path) else { return nil }
        path = fileURL.path
        modifiedAt = attrs[.modificationDate] as? Date
        fileSize = attrs[.size] as? UInt64
        fileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}

/// Outcome of reading, decoding, validating, and preparing a sibling handoff
/// off-actor. Only `.loaded` populates the cache.
enum HandoffLoadOutcome<Value: Sendable>: Sendable {
    case loaded(Value)
    case missing
    case invalid
    case cancelled
}

/// How a cache reacts when the file stamp changes while a load is in flight.
enum HandoffStampChangePolicy: Sendable {
    /// Retry up to `limit` times when the stamp changes, and clear/return
    /// `.missing` if the file disappears before the post-load stamp check.
    case retry(limit: Int)
    /// Return the loaded result without caching it (no retry).
    case discard
}

/// Single-entry, file-stamped async cache shared by the sibling handoff
/// loaders (`songs.json`, `statistics.json`, and the artwork catalog index).
/// Heavy file I/O and preparation run in a detached task; actor isolation
/// serializes cache access and cancellation propagates to the detached work.
actor FileStampedLoadCache<Value: Sendable> {
    private var cachedStamp: HandoffFileStamp?
    private var cachedValue: Value?

    var cachedEntryCount: Int { cachedValue == nil ? 0 : 1 }

    func clear() {
        cachedStamp = nil
        cachedValue = nil
    }

    func load(
        fileURL: URL,
        priority: TaskPriority = .userInitiated,
        stampChangePolicy: HandoffStampChangePolicy = .retry(limit: 2),
        transform: @escaping @Sendable (Data, URL) -> HandoffLoadOutcome<Value>
    ) async -> HandoffLoadOutcome<Value> {
        await loadSource(
            fileURL: fileURL,
            attempt: 0,
            priority: priority,
            stampChangePolicy: stampChangePolicy
        ) { url in
            guard let data = try? Data(contentsOf: url) else { return .missing }
            if Task.isCancelled { return .cancelled }
            return transform(data, url)
        }
    }

    /// For readers that open the file directly, such as DuckDB.
    func loadSource(
        fileURL: URL,
        transform: @escaping @Sendable (URL) -> HandoffLoadOutcome<Value>
    ) async -> HandoffLoadOutcome<Value> {
        await loadSource(fileURL: fileURL, attempt: 0, priority: .userInitiated,
                         stampChangePolicy: .retry(limit: 2), transform: transform)
    }

    private func loadSource(
        fileURL: URL,
        attempt: Int,
        priority: TaskPriority,
        stampChangePolicy: HandoffStampChangePolicy,
        transform: @escaping @Sendable (URL) -> HandoffLoadOutcome<Value>
    ) async -> HandoffLoadOutcome<Value> {
        if Task.isCancelled { return .cancelled }
        guard let key = HandoffFileStamp(fileURL: fileURL) else {
            clear()
            return .missing
        }
        if key == cachedStamp, let cachedValue {
            return .loaded(cachedValue)
        }
        if cachedStamp != key {
            clear()
        }

        // Perform heavy file read, decode, validation, folding, and sorting off-actor.
        let task = Task.detached(priority: priority) { () -> HandoffLoadOutcome<Value> in
            if Task.isCancelled { return .cancelled }
            let outcome = transform(fileURL)
            if Task.isCancelled { return .cancelled }
            return outcome
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if Task.isCancelled { return .cancelled }

        guard let currentKey = HandoffFileStamp(fileURL: fileURL) else {
            switch stampChangePolicy {
            case .retry:
                clear()
                return .missing
            case .discard:
                return result
            }
        }
        if currentKey != key {
            switch stampChangePolicy {
            case let .retry(limit):
                if attempt < limit {
                    return await loadSource(
                        fileURL: fileURL,
                        attempt: attempt + 1,
                        priority: priority,
                        stampChangePolicy: stampChangePolicy,
                        transform: transform
                    )
                }
                return result
            case .discard:
                return result
            }
        }
        switch result {
        case let .loaded(value):
            cachedStamp = key
            cachedValue = value
        case .missing, .invalid:
            clear()
        case .cancelled:
            break
        }
        return result
    }
}
