import CryptoKit
import Foundation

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

    private static let required = ["dashboard", "days", "replay", "insights", "statistics", "songs", "song_behavior", "eras"]
    private static let optional = ["library_insights", "topography", "discovery"]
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

    private static func validatedManifest(in directory: URL, matching input: URL?) throws -> Manifest {
        let file = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: file),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == 1 || manifest.version == 2,
              manifest.id.uuidString == directory.lastPathComponent,
              input.map({ identity($0) == manifest.source }) ?? true,
              Set(required).isSubset(of: manifest.reports.keys),
              Set(manifest.reports.keys).isSubset(of: Set(required + optional)) else {
            throw ImportFailure.validationFailed("Import manifest missing or source mismatch.")
        }
        for name in required + optional {
            let report = directory.appendingPathComponent("\(name).json")
            let attributes = try? FileManager.default.attributesOfItem(atPath: report.path)
            if let metadata = manifest.reports[name] {
                guard metadata.schemaVersion == 1, attributes?[.size] as? Int == metadata.bytes,
                      let contents = try? Data(contentsOf: report, options: .mappedIfSafe),
                      Data(SHA256.hash(data: contents)) == metadata.digest else {
                    throw ImportFailure.validationFailed("Missing or changed \(name) report.")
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
                  database.bytes > 0,
                  let contents = try? Data(contentsOf: databaseFile, options: .mappedIfSafe),
                  Data(SHA256.hash(data: contents)) == database.digest else {
                throw ImportFailure.validationFailed("Missing or changed listening database.")
            }
        } else if databaseAttributes != nil, manifest.version != 1 {
            throw ImportFailure.validationFailed("Unexpected listening database.")
        }
        return manifest
    }

    static func checkedDashboard(in directory: URL, matching input: URL?) throws -> URL {
        _ = try validatedManifest(in: directory, matching: input)
        return directory.appendingPathComponent("dashboard.json")
    }

    /// Returns the report URL only when the generation manifest lists it and
    /// every listed report still verifies. Legacy v1 stray files stay unlisted.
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
        var reports: [String: Report] = [:]
        for name in Self.required + Self.optional {
            if cancelled() { throw ImportFailure.cancelled }
            let report = Self.optional.contains(name) && !successful.contains(name)
                ? nil : try? autoreleasepool { try inspect(name) }
            if let report {
                reports[name] = report
            } else if Self.optional.contains(name) {
                // A failed optional command may have written a partial file before exiting.
                let file = directory.appendingPathComponent("\(name).json")
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
            } else {
                throw ImportFailure.validationFailed("Missing or invalid \(name).json.")
            }
        }
        guard reports["replay"]?.through == reports["insights"]?.through,
              reports["songs"]?.through == reports["song_behavior"]?.through else {
            throw ImportFailure.validationFailed("Dependent reports disagree on coverage.")
        }
        let database = try inspectDatabase(in: directory)
        let manifest = Manifest(
            version: 2,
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
        return dashboard
    }
}
