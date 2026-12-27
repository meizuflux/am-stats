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
        let digest: Data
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

    private static let legacyRequired = ["dashboard", "days", "replay", "insights", "statistics", "songs", "song_behavior", "eras"]
    private static let legacyOptional = ["library_insights", "topography", "discovery"]
    private static let coreRequired = ["dashboard", "days", "songs"]
    private static let allReports = ["dashboard", "days", "replay", "insights", "statistics", "songs", "song_behavior", "eras", "library_insights", "topography", "discovery"]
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

    /// A legacy flat file is safe for default launch, but cannot prove which export it belongs to.
    static func current(in root: URL, matching input: URL? = nil) throws -> URL {
        let pointer = root.appendingPathComponent("current.json")
        if !FileManager.default.fileExists(atPath: pointer.path), input == nil {
            return root.appendingPathComponent("dashboard.json")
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
        let dashboardURL = URL(fileURLWithPath: sourcePath)
        guard dashboardURL.lastPathComponent == "dashboard.json" else { return nil }
        let directory = dashboardURL.deletingLastPathComponent()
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
        let manifest = try validateManifest(in: standardized, matching: input, verifyDigests: false)
        validationLock.withLock {
            if validationCache.count >= maxValidationCacheEntries { validationCache.removeAll(keepingCapacity: true) }
            validationCache[key] = manifest
        }
        return manifest
    }

    /// Normal open/read validation checks manifest structure, report set, file
    /// existence, and exact manifest sizes with cheap stat calls. Full-file
    /// SHA-256 verification is reserved for publication, explicit integrity
    /// checks, and destructive data controls.
    private static func validateManifest(
        in directory: URL,
        matching input: URL?,
        verifyDigests: Bool
    ) throws -> Manifest {
        let file = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: file),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              (1...3).contains(manifest.version),
              manifest.id.uuidString == directory.lastPathComponent,
              input.map({ identity($0) == manifest.source }) ?? true,
              Set(manifest.reports.keys).isSubset(of: Set(allReports)) else {
            throw ImportFailure.validationFailed("Import manifest missing or source mismatch.")
        }
        let required = manifest.version == 3 ? coreRequired : legacyRequired
        guard Set(required).isSubset(of: manifest.reports.keys) else {
            throw ImportFailure.validationFailed("Import manifest missing required reports.")
        }
        for name in allReports {
            let report = directory.appendingPathComponent("\(name).json")
            let attributes = try? FileManager.default.attributesOfItem(atPath: report.path)
            if let metadata = manifest.reports[name] {
                guard metadata.schemaVersion == 1, attributes?[.size] as? Int == metadata.bytes else {
                    throw ImportFailure.validationFailed("Missing or changed \(name) report.")
                }
                if verifyDigests {
                    guard let contents = try? Data(contentsOf: report, options: .mappedIfSafe),
                          Data(SHA256.hash(data: contents)) == metadata.digest else {
                        throw ImportFailure.validationFailed("Missing or changed \(name) report.")
                    }
                }
            } else if attributes != nil, !(manifest.version == 1 && name == "topography") {
                throw ImportFailure.validationFailed("Unexpected \(name) report.")
            }
        }
        let databaseFile = directory.appendingPathComponent(databaseFileName)
        let databaseAttributes = try? FileManager.default.attributesOfItem(atPath: databaseFile.path)
        if let database = manifest.database {
            guard database.schemaVersion == 1,
                  let attributes = databaseAttributes,
                  attributes[.size] as? Int == database.bytes,
                  database.bytes > 0 else {
                throw ImportFailure.validationFailed("Missing or changed listening database.")
            }
            if verifyDigests {
                guard let contents = try? Data(contentsOf: databaseFile, options: .mappedIfSafe),
                      Data(SHA256.hash(data: contents)) == database.digest else {
                    throw ImportFailure.validationFailed("Missing or changed listening database.")
                }
            }
        } else if manifest.version == 3 {
            throw ImportFailure.validationFailed("Missing listening database.")
        } else if databaseAttributes != nil, manifest.version != 1 {
            throw ImportFailure.validationFailed("Unexpected listening database.")
        }
        return manifest
    }

    /// Explicit integrity verification: validates the manifest and re-hashes
    /// every listed report and the listening database against manifest digests.
    /// Used by `--verify`, tests, and destructive snapshot operations.
    static func verifyIntegrity(in directory: URL, matching input: URL? = nil) throws {
        _ = try validateManifest(in: directory.standardizedFileURL, matching: input, verifyDigests: true)
    }

    static func checkedDashboard(in directory: URL, matching input: URL?) throws -> URL {
        _ = try validatedManifest(in: directory, matching: input)
        return directory.appendingPathComponent("dashboard.json")
    }

    /// Returns the report URL only when the generation manifest lists it and
    /// open-path validation passes (structure and exact sizes; digests are
    /// checked explicitly by `verifyIntegrity`). Legacy v1 stray files stay unlisted.
    static func verifiedTopography(in directory: URL) -> URL? {
        guard let manifest = try? validatedManifest(in: directory, matching: nil),
              manifest.reports["topography"] != nil else { return nil }
        return directory.appendingPathComponent("topography.json")
    }

    /// Returns the private DuckDB snapshot URL when listed in the manifest and
    /// open-path validation passes (digests are checked by `verifyIntegrity`).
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
        return Report(schemaVersion: 1, bytes: data.count, digest: Data(SHA256.hash(data: data)), through: through)
    }

    private func inspectDatabase(in directory: URL) throws -> Report? {
        let url = directory.appendingPathComponent(Self.databaseFileName)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let size = attributes[.size] as? Int ?? 0
        guard size > 0, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw ImportFailure.validationFailed("Invalid listening database asset.")
        }
        return Report(
            schemaVersion: 1,
            bytes: data.count,
            digest: Data(SHA256.hash(data: data)),
            through: nil
        )
    }

    func publish(successful: Set<String>, cancelled: () -> Bool) throws -> URL {
        let dashboard = directory.appendingPathComponent("dashboard.json")
        try SnapshotValidator.validate(dashboard)
        let fm = FileManager.default
        let legacyComplete = Self.legacyRequired.allSatisfy {
            fm.fileExists(atPath: directory.appendingPathComponent("\($0).json").path)
        }
        let manifestVersion = legacyComplete ? 2 : 3
        let required = manifestVersion == 3 ? Self.coreRequired : Self.legacyRequired
        var reports: [String: Report] = [:]
        for name in Self.allReports {
            if cancelled() { throw ImportFailure.cancelled }
            let isRequired = required.contains(name)
            let file = directory.appendingPathComponent("\(name).json")
            if !isRequired && !successful.contains(name) {
                // A failed optional command may have written a partial file before exiting.
                if fm.fileExists(atPath: file.path) {
                    try fm.removeItem(at: file)
                }
                continue
            }
            let report = try? autoreleasepool { try inspect(name) }
            if let report {
                reports[name] = report
            } else if isRequired {
                throw ImportFailure.validationFailed("Missing or invalid \(name).json.")
            } else if fm.fileExists(atPath: file.path) {
                try fm.removeItem(at: file)
            }
        }
        if let replayThrough = reports["replay"]?.through,
           let insightsThrough = reports["insights"]?.through,
           replayThrough != insightsThrough {
            throw ImportFailure.validationFailed("Dependent reports disagree on coverage.")
        }
        if let songsThrough = reports["songs"]?.through,
           let behaviorThrough = reports["song_behavior"]?.through,
           songsThrough != behaviorThrough {
            throw ImportFailure.validationFailed("Dependent reports disagree on coverage.")
        }
        let database = try inspectDatabase(in: directory)
        if manifestVersion == 3 && database == nil {
            throw ImportFailure.validationFailed("Missing listening database.")
        }
        let manifest = Manifest(
            version: manifestVersion,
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
        // The freshly published manifest was just validated and its digests were
        // computed in memory; remember it for both matching and unqualified opens.
        let fingerprint = Self.directoryFingerprint(directory)
        Self.validationLock.withLock {
            if Self.validationCache.count + 2 > Self.maxValidationCacheEntries {
                Self.validationCache.removeAll(keepingCapacity: true)
            }
            let identities: [String?] = [source, nil]
            for inputIdentity in identities {
                Self.validationCache[ValidationKey(fingerprint: fingerprint, inputIdentity: inputIdentity)] = manifest
            }
        }
        return dashboard
    }
}
