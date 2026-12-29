import Foundation

enum ListeningDatabaseLocation {
    static let fileName = "listening.duckdb"

    /// True only for a direct `listening.duckdb` path.
    static func acceptsSourcePath(_ sourcePath: String?) -> Bool {
        guard let sourcePath, !sourcePath.isEmpty else { return false }
        return URL(fileURLWithPath: sourcePath).lastPathComponent == fileName
    }

    /// Resolves a direct `listening.duckdb` path. Managed generations must list
    /// and verify the database in their manifest; standalone files resolve only
    /// when they exist. Missing files return nil.
    static func url(beside sourcePath: String?) -> URL? {
        guard let sourcePath, acceptsSourcePath(sourcePath) else { return nil }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        let directory = sourceURL.deletingLastPathComponent()
        if SnapshotResolver.isGeneration(directory) {
            guard let verified = SnapshotResolver.verifiedListeningDatabase(in: directory),
                  verified.standardizedFileURL.path == sourceURL.standardizedFileURL.path else {
                return nil
            }
            return verified
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return sourceURL
    }

    static func siblingURL(named name: String, beside sourcePath: String?) -> URL? {
        guard let sourcePath, acceptsSourcePath(sourcePath) else { return nil }
        return URL(fileURLWithPath: sourcePath)
            .deletingLastPathComponent()
            .appendingPathComponent(name)
    }
}
