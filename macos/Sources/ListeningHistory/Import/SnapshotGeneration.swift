import Foundation

/// Stages immutable generation contents, then atomically publishes the pointer.
struct SnapshotGeneration {
    private typealias Asset = SnapshotFormat.Asset
    private let root: URL
    private let source: String
    let id = UUID()
    let directory: URL

    init(root: URL, input: URL, additionalInputs: [URL] = []) throws {
        self.root = root
        source = SnapshotFormat.identity([input] + additionalInputs)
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

    private func inspectDatabase(in directory: URL) throws -> Asset? {
        let url = directory.appendingPathComponent(ListeningDatabaseLocation.fileName)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let size = attributes[.size] as? Int ?? 0
        guard size > 0 else {
            throw ImportFailure.validationFailed("Invalid listening database asset.")
        }
        return Asset(schemaVersion: ListeningDatabase.schemaVersion, bytes: size, through: nil)
    }

    func publish(alreadyValidated: Bool = false, cancelled: () -> Bool) throws -> URL {
        let databaseURL = directory.appendingPathComponent(ListeningDatabaseLocation.fileName)
        if !alreadyValidated {
            try SnapshotValidator.validate(databaseURL, expectedSnapshotID: id.uuidString)
        }
        if cancelled() { throw ImportFailure.cancelled }
        let database = try inspectDatabase(in: directory)
        guard database != nil else {
            throw ImportFailure.validationFailed("Missing listening database.")
        }
        let manifest = SnapshotFormat.Manifest(
            version: SnapshotFormat.version,
            id: id,
            generatedAt: Date(),
            source: source,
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
