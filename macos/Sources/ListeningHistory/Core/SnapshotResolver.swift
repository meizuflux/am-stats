import Darwin
import Foundation

/// Metadata-only identity for an export location; never reads file contents.
/// Stamp entries are [size, mtime sec, mtime nsec, ctime sec, ctime nsec, inode, device].
struct SnapshotSourceFingerprint: Hashable, Sendable {
    let directoryPath: String
    let files: [String: [Int64]]
}

struct SnapshotValidationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Resolves a pointer once, then reads the pinned generation without publishing or repairing it.
enum SnapshotResolver {
    private typealias Manifest = SnapshotFormat.Manifest
    private static let databaseFileName = ListeningDatabaseLocation.fileName

    private struct ValidationKey: Hashable {
        let fingerprint: SnapshotSourceFingerprint
        let inputIdentity: String?
    }
    private static let validationLock = NSLock()
    nonisolated(unsafe) private static var validationCache: [ValidationKey: Manifest] = [:]
    private static let maxValidationCacheEntries = 16

    /// A flat database without a pointer is safe for default launch, but cannot
    /// prove which export it belongs to.
    static func current(in root: URL, matching input: URL? = nil) throws(SnapshotValidationError) -> URL {
        let pointer = root.appendingPathComponent("current.json")
        if !FileManager.default.fileExists(atPath: pointer.path), input == nil {
            return root.appendingPathComponent(databaseFileName)
        }
        guard let data = try? Data(contentsOf: pointer),
              let current = try? JSONDecoder().decode(SnapshotFormat.Pointer.self, from: data) else {
            throw SnapshotValidationError("No readable current import.")
        }
        let directory = SnapshotFormat.directory(in: root, id: current.id)
        return try checkedDashboard(in: directory, matching: input)
    }

    static func isGeneration(_ directory: URL) -> Bool {
        directory.deletingLastPathComponent().lastPathComponent == "snapshots"
            && UUID(uuidString: directory.lastPathComponent) != nil
    }

    private static func fileStamp(at url: URL) -> [Int64]? {
        var info = stat()
        guard url.path.withCString({ stat($0, &info) }) == 0 else { return nil }
        return [
            Int64(info.st_size), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec),
            Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec), Int64(info.st_ino), Int64(info.st_dev)
        ]
    }

    private static func directoryFingerprint(_ directory: URL) -> SnapshotSourceFingerprint {
        let standardized = directory.standardizedFileURL
        let names = (try? FileManager.default.contentsOfDirectory(atPath: standardized.path)) ?? []
        var files: [String: [Int64]] = [:]
        for name in names { files[name] = fileStamp(at: standardized.appendingPathComponent(name)) ?? [] }
        return SnapshotSourceFingerprint(directoryPath: standardized.path, files: files)
    }

    static func sourceFingerprint(beside sourcePath: String) -> SnapshotSourceFingerprint? {
        guard ListeningDatabaseLocation.acceptsSourcePath(sourcePath) else { return nil }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        let directory = sourceURL.deletingLastPathComponent()
        if isGeneration(directory) { return directoryFingerprint(directory) }
        let standardized = directory.standardizedFileURL
        let database = standardized.appendingPathComponent(databaseFileName)
        let files = fileStamp(at: database).map { [databaseFileName: $0] } ?? [:]
        return SnapshotSourceFingerprint(directoryPath: standardized.path, files: files)
    }

    static func invalidateValidationCache() {
        validationLock.withLock { validationCache.removeAll() }
    }

    private static func validatedManifest(in directory: URL, matching input: URL?) throws(SnapshotValidationError) -> Manifest {
        let standardized = directory.standardizedFileURL
        let key = ValidationKey(fingerprint: directoryFingerprint(standardized), inputIdentity: input.map { SnapshotFormat.identity($0) })
        if let cached = validationLock.withLock({ validationCache[key] }) { return cached }
        let manifest = try validateManifest(in: standardized, matching: input)
        validationLock.withLock {
            if validationCache.count >= maxValidationCacheEntries { validationCache.removeAll(keepingCapacity: true) }
            validationCache[key] = manifest
        }
        return manifest
    }

    private static func validateManifest(in directory: URL, matching input: URL?) throws(SnapshotValidationError) -> Manifest {
        let file = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: file),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == SnapshotFormat.version,
              manifest.id.uuidString == directory.lastPathComponent,
              input.map({ SnapshotFormat.identity($0) == manifest.source }) ?? true,
              Set(manifest.reports.keys).isSubset(of: Set(SnapshotFormat.allReports)) else {
            throw SnapshotValidationError("Import manifest missing or source mismatch.")
        }
        for (name, metadata) in manifest.reports {
            let report = directory.appendingPathComponent("\(name).json")
            let attributes = try? FileManager.default.attributesOfItem(atPath: report.path)
            guard metadata.schemaVersion == 1,
                  let size = attributes?[.size] as? Int,
                  metadata.bytes > 0, size == metadata.bytes else {
                throw SnapshotValidationError("Missing or changed \(name) report.")
            }
        }
        let databaseFile = directory.appendingPathComponent(databaseFileName)
        let databaseAttributes = try? FileManager.default.attributesOfItem(atPath: databaseFile.path)
        guard let database = manifest.database,
              database.schemaVersion == 1,
              let size = databaseAttributes?[.size] as? Int,
              database.bytes > 0, size == database.bytes else {
            throw SnapshotValidationError("Missing or changed listening database.")
        }
        return manifest
    }

    static func checkedDashboard(in directory: URL, matching input: URL?) throws(SnapshotValidationError) -> URL {
        _ = try validatedManifest(in: directory, matching: input)
        return directory.appendingPathComponent(databaseFileName)
    }

    /// Returns the report URL only when the generation manifest lists it.
    static func verifiedTopography(in directory: URL) -> URL? {
        guard let manifest = try? validatedManifest(in: directory, matching: nil),
              manifest.reports["topography"] != nil else { return nil }
        return directory.appendingPathComponent("topography.json")
    }

    /// Returns the verified private DuckDB snapshot URL when listed in the manifest.
    static func verifiedListeningDatabase(in directory: URL) -> URL? {
        guard let manifest = try? validatedManifest(in: directory, matching: nil),
              manifest.database != nil else { return nil }
        return directory.appendingPathComponent(databaseFileName)
    }
}
