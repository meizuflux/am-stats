import Foundation

enum ListeningDatabaseLocation {
    static let fileName = "listening.duckdb"

    /// True for a direct `listening.duckdb` path or a legacy `dashboard.json`
    /// fixture path. Other paths never resolve snapshot siblings.
    static func acceptsSourcePath(_ sourcePath: String?) -> Bool {
        guard let sourcePath, !sourcePath.isEmpty else { return false }
        let name = URL(fileURLWithPath: sourcePath).lastPathComponent
        return name == fileName || name == "dashboard.json"
    }

    /// Resolves the database for a direct `listening.duckdb` path or beside a
    /// legacy `dashboard.json` fixture. Managed generations must list and
    /// verify the database in their manifest; standalone files resolve only
    /// when they exist. Missing files return nil.
    static func url(beside sourcePath: String?) -> URL? {
        guard let sourcePath, acceptsSourcePath(sourcePath) else { return nil }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        let isDirectDatabase = sourceURL.lastPathComponent == fileName
        let directory = sourceURL.deletingLastPathComponent()
        if SnapshotResolver.isGeneration(directory) {
            guard let verified = SnapshotResolver.verifiedListeningDatabase(in: directory) else {
                return nil
            }
            if isDirectDatabase,
               verified.standardizedFileURL.path != sourceURL.standardizedFileURL.path {
                return nil
            }
            return verified
        }
        let url = isDirectDatabase
            ? sourceURL
            : directory.appendingPathComponent(fileName, isDirectory: false)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return url
    }

    /// Standalone fixtures only. Managed snapshots never use disposable JSON siblings.
    static func standaloneReport(named name: String, beside path: String?) -> URL? {
        guard let path, FormatSupport.isDashboardPath(path) else { return nil }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        guard !SnapshotResolver.isGeneration(directory) else { return nil }
        return directory.appendingPathComponent(name)
    }

    static func siblingURL(named name: String, beside sourcePath: String?) -> URL? {
        guard let sourcePath, acceptsSourcePath(sourcePath) else { return nil }
        return URL(fileURLWithPath: sourcePath)
            .deletingLastPathComponent()
            .appendingPathComponent(name)
    }
}
