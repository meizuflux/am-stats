import Darwin
import DuckDB
import Foundation

/// On-disk identity for one read-only DuckDB snapshot file. Device and inode
/// catch atomic replacements that happen to preserve size and modification time.
struct ListeningDatabaseFileIdentity: Hashable, Sendable {
    let path: String
    let byteSize: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let device: UInt64
    let inode: UInt64
}

struct ReadOnlyDatabaseHandle: Sendable {
    let identity: ListeningDatabaseFileIdentity
    let database: Database
    let metadata: [String: String]
    let coverage: ListeningDatabaseCoverage
}

/// Serializes the single active read-only DuckDB handle. Only one snapshot file
/// is cached at a time: switching snapshot URLs or replacing a file closes the
/// previous handle immediately, and cache growth is bounded to one entry.
final class ReadOnlyDatabaseHandleCache: @unchecked Sendable {
    static let shared = ReadOnlyDatabaseHandleCache()

    private struct ValidatedMetadata {
        let metadata: [String: String]
        let coverage: ListeningDatabaseCoverage
    }

    private struct Entry {
        let identity: ListeningDatabaseFileIdentity
        let database: Database
        var validated: ValidatedMetadata?
    }

    private let lock = NSLock()
    private var current: Entry?
    private var opens = 0

    /// Reuses the cached read-only database for sibling readers that validate
    /// their own schema capability, without requiring core listening metadata.
    func acquireDatabase(for url: URL) throws -> Database {
        let identity = try ListeningDatabase.fileIdentity(at: url)

        lock.lock()
        if let cached = current, cached.identity == identity {
            let database = cached.database
            lock.unlock()
            return database
        }
        let stale = current
        current = nil
        lock.unlock()
        _ = stale

        let opened = try ListeningDatabase.openReadOnlyDatabase(at: url)

        lock.lock()
        opens += 1
        if let cached = current, cached.identity == identity {
            let database = cached.database
            lock.unlock()
            return database
        }
        current = Entry(identity: identity, database: opened, validated: nil)
        lock.unlock()
        return opened
    }

    func acquire(for url: URL) throws -> ReadOnlyDatabaseHandle {
        let identity = try ListeningDatabase.fileIdentity(at: url)

        lock.lock()
        if let cached = current, cached.identity == identity {
            if let validated = cached.validated {
                let handle = ReadOnlyDatabaseHandle(
                    identity: cached.identity,
                    database: cached.database,
                    metadata: validated.metadata,
                    coverage: validated.coverage)
                lock.unlock()
                return handle
            }
            let database = cached.database
            lock.unlock()
            do {
                let validated = try ListeningDatabase.validateReadOnlyDatabase(database)
                let wrapped = ValidatedMetadata(
                    metadata: validated.metadata, coverage: validated.coverage)
                lock.lock()
                if let latest = current, latest.identity == identity {
                    current?.validated = wrapped
                    let handle = ReadOnlyDatabaseHandle(
                        identity: latest.identity,
                        database: latest.database,
                        metadata: validated.metadata,
                        coverage: validated.coverage)
                    lock.unlock()
                    return handle
                }
                lock.unlock()
                return try acquire(for: url)
            } catch {
                lock.lock()
                if current?.identity == identity {
                    current = nil
                }
                lock.unlock()
                throw error
            }
        }
        let stale = current
        current = nil
        lock.unlock()
        _ = stale

        let opened = try ListeningDatabase.openReadOnlyHandle(at: url, identity: identity)

        lock.lock()
        opens += 1
        if let cached = current, cached.identity == identity {
            if let validated = cached.validated {
                let handle = ReadOnlyDatabaseHandle(
                    identity: cached.identity,
                    database: cached.database,
                    metadata: validated.metadata,
                    coverage: validated.coverage)
                lock.unlock()
                return handle
            }
            current?.validated = ValidatedMetadata(
                metadata: opened.metadata, coverage: opened.coverage)
            let handle = ReadOnlyDatabaseHandle(
                identity: cached.identity,
                database: cached.database,
                metadata: opened.metadata,
                coverage: opened.coverage)
            lock.unlock()
            return handle
        }
        current = Entry(
            identity: identity,
            database: opened.database,
            validated: ValidatedMetadata(metadata: opened.metadata, coverage: opened.coverage))
        lock.unlock()
        return opened
    }

    func invalidate() {
        lock.lock()
        let stale = current
        current = nil
        lock.unlock()
        _ = stale
    }

    func entryCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return current == nil ? 0 : 1
    }

    func openCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return opens
    }

    func cachedDatabase(forPath path: String) -> Database? {
        lock.lock()
        defer { lock.unlock() }
        guard let current, current.identity.path == path else { return nil }
        return current.database
    }
}

extension ListeningDatabase {
    fileprivate static func fileIdentity(at url: URL) throws -> ListeningDatabaseFileIdentity {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw ListeningDatabaseError.missingDatabase
        }
        var info = stat()
        guard url.path.withCString({ stat($0, &info) }) == 0 else {
            throw ListeningDatabaseError.missingDatabase
        }
        return ListeningDatabaseFileIdentity(
            path: url.standardizedFileURL.path,
            byteSize: Int64(info.st_size),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino)
        )
    }

    fileprivate static func openReadOnlyDatabase(at url: URL) throws -> Database {
        do {
            let configuration = Database.Configuration()
            try configuration.setValue("READ_ONLY", forKey: "access_mode")
            return try Database(store: .file(at: url), configuration: configuration)
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    fileprivate static func validateReadOnlyDatabase(
        _ database: Database
    ) throws -> (metadata: [String: String], coverage: ListeningDatabaseCoverage) {
        do {
            let connection = try database.connect()
            let metadata = try readMetadata(connection)
            guard let rawVersion = metadata["schema_version"],
                  let version = Int(rawVersion) else {
                throw ListeningDatabaseError.invalidDatabase
            }
            guard version == schemaVersion else {
                throw ListeningDatabaseError.unsupportedSchema(version)
            }
            let bounds = try connection.query("""
                SELECT CAST(activity_start_day AS VARCHAR),
                       CAST(activity_end_day AS VARCHAR),
                       CAST(activity_available AS INTEGER),
                       CAST(daily_start_day AS VARCHAR),
                       CAST(daily_through_day AS VARCHAR),
                       CAST(daily_available AS INTEGER),
                       schema_version
                FROM v_coverage_bounds
                LIMIT 1
                """)
            guard bounds.rowCount == 1,
                  bounds[6].cast(to: String.self)[0] == String(schemaVersion) else {
                throw ListeningDatabaseError.invalidDatabase
            }
            let dailyAvailable = (bounds[5].cast(to: Int32.self)[0] ?? 0) != 0
            let coverage = ListeningDatabaseCoverage(
                activityStartDate: validatedDate(bounds[0].cast(to: String.self)[0]),
                activityEndDate: validatedDate(bounds[1].cast(to: String.self)[0]),
                dailyTracksAvailable: dailyAvailable,
                dailyTracksStartDate: validatedDate(bounds[3].cast(to: String.self)[0]),
                dailyTracksThroughDate: validatedDate(bounds[4].cast(to: String.self)[0]),
                subscription: SubscriptionScope.load(connection: connection))
            return (metadata, coverage)
        } catch let error as ListeningDatabaseError {
            throw error
        } catch {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    fileprivate static func openReadOnlyHandle(
        at url: URL,
        identity: ListeningDatabaseFileIdentity
    ) throws -> ReadOnlyDatabaseHandle {
        let database = try openReadOnlyDatabase(at: url)
        let (metadata, coverage) = try validateReadOnlyDatabase(database)
        return ReadOnlyDatabaseHandle(
            identity: identity,
            database: database,
            metadata: metadata,
            coverage: coverage)
    }

    static func invalidateReadOnlyCache() {
        ReadOnlyDatabaseHandleCache.shared.invalidate()
    }

    static func readOnlyCacheEntryCount() -> Int {
        ReadOnlyDatabaseHandleCache.shared.entryCount()
    }

    static func readOnlyCacheOpenCount() -> Int {
        ReadOnlyDatabaseHandleCache.shared.openCount()
    }

    static func readOnlyCachedDatabase(at url: URL) -> Database? {
        ReadOnlyDatabaseHandleCache.shared.cachedDatabase(forPath: url.standardizedFileURL.path)
    }

    private static func validatedDate(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, let date = CivilDate.parseISO(raw),
              CivilDate.isSupported(date) else { return nil }
        return raw
    }

    private static func readMetadata(_ connection: Connection) throws -> [String: String] {
        let result = try connection.query("SELECT key, value FROM metadata")
        guard result.columnCount == 2 else { throw ListeningDatabaseError.invalidDatabase }
        let keys = result[0].cast(to: String.self)
        let values = result[1].cast(to: String.self)
        var metadata: [String: String] = [:]
        for (key, value) in zip(keys, values) {
            if let key, let value { metadata[key] = value }
        }
        return metadata
    }
}
