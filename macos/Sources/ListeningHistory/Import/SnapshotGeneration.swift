import Foundation

/// Stages immutable generation contents, then atomically publishes the pointer.
struct SnapshotGeneration {
    private typealias Report = SnapshotFormat.Report
    private let root: URL
    private let source: String
    private let id = UUID()
    let directory: URL

    init(root: URL, input: URL) throws {
        self.root = root
        source = SnapshotFormat.identity(input)
        directory = SnapshotFormat.directory(in: root, id: id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    // Preserve the import workflow's diagnostic contract at its boundary.
    static func current(in root: URL, matching input: URL? = nil) throws -> URL {
        do { return try SnapshotResolver.current(in: root, matching: input) }
        catch { throw ImportFailure.validationFailed(error.message) }
    }

    static func checkedDashboard(in directory: URL, matching input: URL?) throws -> URL {
        do { return try SnapshotResolver.checkedDashboard(in: directory, matching: input) }
        catch { throw ImportFailure.validationFailed(error.message) }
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
        let url = directory.appendingPathComponent(ListeningDatabaseLocation.fileName)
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
        let databaseURL = directory.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try SnapshotValidator.validate(databaseURL)
        if cancelled() { throw ImportFailure.cancelled }
        let fm = FileManager.default
        // Core data lives only in listening.duckdb. Remove known disposable
        // staged duplicates only after the database has validated.
        for name in SnapshotFormat.disposableCoreReports {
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
        for name in SnapshotFormat.optionalReports {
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
        let manifest = SnapshotFormat.Manifest(
            version: SnapshotFormat.version,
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
        try encoder.encode(SnapshotFormat.Pointer(id: id)).write(to: pointer, options: .atomic)
        return databaseURL
    }
}

extension SnapshotValidator {
    static func validate(_ url: URL) throws {
        if let message = errorMessage(for: url) {
            throw ImportFailure.validationFailed(message)
        }
    }
}
