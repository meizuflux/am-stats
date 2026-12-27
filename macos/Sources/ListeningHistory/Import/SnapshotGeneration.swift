import CryptoKit
import Darwin
import Foundation

/// Metadata-only identity for an export location; never reads file contents.
/// Stamp entries are [size, mtime sec, mtime nsec, ctime sec, ctime nsec, inode, device].
struct SnapshotSourceFingerprint: Hashable, Sendable {
    let directoryPath: String; let files: [String: [Int64]]
}

/// Each reader pins a concrete directory. Only current.json is replaced on publication.
struct SnapshotGeneration {
    private struct Pointer: Codable {
        let id: UUID
    }
    private struct Report: Codable {
        let schemaVersion: Int
        let bytes: Int
        let through: String?
    }
    private struct Manifest: Codable {
        let version: Int
        let id: UUID
        let generatedAt: Date
        let source: String
        let reports: [String: Report]
        let database: Report?
    }

    private struct ValidationKey: Hashable {
        let fingerprint: SnapshotSourceFingerprint; let inputIdentity: String?
    }
    private static let validationLock = NSLock()
    nonisolated(unsafe) private static var validationCache: [ValidationKey: Manifest] = [:]
    private static let maxValidationCacheEntries = 16

    private static let disposableCoreReports = ["dashboard", "days", "songs", "library_insights"]
    private static let optionalReports = ["replay", "insights", "statistics", "song_behavior", "eras", "topography", "discovery"]
    // Older generations may still list core JSON reports; they remain readable
    // only when the required listening database is present.
    private static let allReports = optionalReports + disposableCoreReports
    private static let databaseFileName = "listening.duckdb"
    private let root: URL
    private let source: String
    private let id = UUID()
    let directory: URL

    // Identity of the export location, not a freshness check. --generate refreshes in-place changes.
    private static func identity(_ input: URL) -> String {
        let path = input.standardizedFileURL.resolvingSymlinksInPath().path
        return Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
    }

    init(root: URL, input: URL) throws {
        self.root = root
        source = Self.identity(input)
        directory = root.appendingPathComponent("snapshots/\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// A flat database without a pointer is safe for default launch, but cannot
    /// prove which export it belongs to.
    static func current(in root: URL, matching input: URL? = nil) throws -> URL {
        let pointer = root.appendingPathComponent("current.json")
        if !FileManager.default.fileExists(atPath: pointer.path), input == nil {
            return root.appendingPathComponent(databaseFileName)
        }
        guard let data = try? Data(contentsOf: pointer),
              let current = try? JSONDecoder().decode(Pointer.self, from: data) else {
            throw ImportFailure.validationFailed("No readable current import.")
        }
        let directory = root.appendingPathComponent("snapshots/\(current.id.uuidString)", isDirectory: true)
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
        guard !sourcePath.isEmpty else { return nil }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard sourceURL.lastPathComponent == databaseFileName
            || sourceURL.lastPathComponent == "dashboard.json" else { return nil }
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

    private static func validatedManifest(in directory: URL, matching input: URL?) throws -> Manifest {
        let standardized = directory.standardizedFileURL
        let key = ValidationKey(fingerprint: directoryFingerprint(standardized), inputIdentity: input.map { identity($0) })
        if let cached = validationLock.withLock({ validationCache[key] }) { return cached }
        let manifest = try validateManifest(in: standardized, matching: input)
        validationLock.withLock {
            if validationCache.count >= maxValidationCacheEntries { validationCache.removeAll(keepingCapacity: true) }
            validationCache[key] = manifest
        }
        return manifest
    }

    private static func validateManifest(in directory: URL, matching input: URL?) throws -> Manifest {
        let file = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: file),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == 3,
              manifest.id.uuidString == directory.lastPathComponent,
              input.map({ identity($0) == manifest.source }) ?? true,
              Set(manifest.reports.keys).isSubset(of: Set(allReports)) else {
            throw ImportFailure.validationFailed("Import manifest missing or source mismatch.")
        }
        for (name, metadata) in manifest.reports {
            let report = directory.appendingPathComponent("\(name).json")
            let attributes = try? FileManager.default.attributesOfItem(atPath: report.path)
            guard metadata.schemaVersion == 1,
                  let size = attributes?[.size] as? Int,
                  metadata.bytes > 0, size == metadata.bytes else {
                throw ImportFailure.validationFailed("Missing or changed \(name) report.")
            }
        }
        let databaseFile = directory.appendingPathComponent(databaseFileName)
        let databaseAttributes = try? FileManager.default.attributesOfItem(atPath: databaseFile.path)
        guard let database = manifest.database,
              database.schemaVersion == 1,
              let size = databaseAttributes?[.size] as? Int,
              database.bytes > 0, size == database.bytes else {
            throw ImportFailure.validationFailed("Missing or changed listening database.")
        }
        return manifest
    }

    static func checkedDashboard(in directory: URL, matching input: URL?) throws -> URL {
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

    private func inspect(_ name: String) throws -> Report {
        let url = directory.appendingPathComponent("\(name).json")
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json[name == "eras" ? "schema_version" : "schemaVersion"] as? Int) == 1 else {
            throw ImportFailure.validationFailed("Invalid \(name) schema.")
        }
        let arrays = ["dashboard": "rows", "replay": "periods", "statistics": "periods",
                      "insights": "insights", "songs": "songs", "song_behavior": "songs",
                      "discovery": "tracks", "topography": "byHour"]
        let objects = ["days": "days", "eras": "primary", "library_insights": "summary",
                       "topography": "byYear"]
        if let key = arrays[name], !(json[key] is [Any]) {
            throw ImportFailure.validationFailed("Expected \(key) array in \(name).")
        }
        if let key = objects[name], !(json[key] is [String: Any]) {
            throw ImportFailure.validationFailed("Expected \(key) object in \(name).")
        }
        let through = (json["through"] ?? json["throughDate"] ?? json["endDate"]) as? String
        if ["replay", "insights", "statistics", "songs", "song_behavior"].contains(name) {
            guard let date = json["through"] as? String, CivilDate.parseISO(date) != nil else {
                throw ImportFailure.validationFailed("Missing or invalid coverage in \(name).")
            }
        }
        return Report(schemaVersion: 1, bytes: data.count, through: through)
    }


    private func songsCoverageThrough(in database: URL) -> String? {
        guard let store = try? ListeningDatabase.readOnlyDatabase(at: database),
              let connection = try? store.connect(),
              let rows = try? connection.query(
                "SELECT CAST(through AS VARCHAR) FROM songs_metadata LIMIT 1"
              ),
              rows.rowCount == 1 else { return nil }
        return rows[0].cast(to: String.self)[0]
    }

    private func inspectDatabase(in directory: URL) throws -> Report? {
        let url = directory.appendingPathComponent(Self.databaseFileName)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let size = attributes[.size] as? Int ?? 0
        guard size > 0 else {
            throw ImportFailure.validationFailed("Invalid listening database asset.")
        }
        return Report(schemaVersion: 1, bytes: size, through: nil)
    }

    func publish(successful: Set<String>, cancelled: () -> Bool) throws -> URL {
        let databaseURL = directory.appendingPathComponent(Self.databaseFileName)
        try SnapshotValidator.validate(databaseURL)
        if cancelled() { throw ImportFailure.cancelled }
        let fm = FileManager.default
        // Core data lives only in listening.duckdb. Remove known disposable
        // staged duplicates only after the database has validated.
        for name in Self.disposableCoreReports {
            if cancelled() { throw ImportFailure.cancelled }
            let file = directory.appendingPathComponent("\(name).json")
            guard fm.fileExists(atPath: file.path) else { continue }
            do {
                try fm.removeItem(at: file)
            } catch {
                throw ImportFailure.validationFailed(
                    "Could not remove temporary import file \(file.lastPathComponent): \(error.localizedDescription)"
                )
            }
        }
        var reports: [String: Report] = [:]
        for name in Self.optionalReports {
            if cancelled() { throw ImportFailure.cancelled }
            let file = directory.appendingPathComponent("\(name).json")
            if !successful.contains(name) {
                // A failed optional command may have written a partial file before exiting.
                if fm.fileExists(atPath: file.path) {
                    try fm.removeItem(at: file)
                }
                continue
            }
            let report = try? autoreleasepool { try inspect(name) }
            if let report {
                reports[name] = report
            } else if fm.fileExists(atPath: file.path) {
                try fm.removeItem(at: file)
            }
        }
        if let replayThrough = reports["replay"]?.through,
           let insightsThrough = reports["insights"]?.through,
           replayThrough != insightsThrough {
            throw ImportFailure.validationFailed("Dependent reports disagree on coverage.")
        }
        if let behaviorThrough = reports["song_behavior"]?.through,
           let songsThrough = songsCoverageThrough(in: databaseURL),
           songsThrough != behaviorThrough {
            throw ImportFailure.validationFailed("Dependent reports disagree on coverage.")
        }
        let database = try inspectDatabase(in: directory)
        guard database != nil else {
            throw ImportFailure.validationFailed("Missing listening database.")
        }
        let manifest = Manifest(
            version: 3,
            id: id,
            generatedAt: Date(),
            source: source,
            reports: reports,
            database: database
        )
        let encoder = JSONEncoder()
        try encoder.encode(manifest).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        let pointer = root.appendingPathComponent("current.json")
        if cancelled() { throw ImportFailure.cancelled }
        try encoder.encode(Pointer(id: id)).write(to: pointer, options: .atomic)
        return databaseURL
    }
}
