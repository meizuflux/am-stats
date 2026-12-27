import Foundation

/// Feature-facing alias for the shared snapshot location rules. Accepts a
/// direct `listening.duckdb` snapshot path or a legacy `dashboard.json` fixture
/// path and resolves the verified DuckDB database. No JSON fallback lives here.
enum FeatureDatabaseLocation {
    static let fileName = ListeningDatabaseLocation.fileName

    static func url(for sourcePath: String?) -> URL? {
        ListeningDatabaseLocation.url(beside: sourcePath)
    }

    static func acceptsSourcePath(_ sourcePath: String?) -> Bool {
        ListeningDatabaseLocation.acceptsSourcePath(sourcePath)
    }

    static func siblingURL(named name: String, beside sourcePath: String?) -> URL? {
        guard let sourcePath, acceptsSourcePath(sourcePath) else { return nil }
        return URL(fileURLWithPath: sourcePath)
            .deletingLastPathComponent()
            .appendingPathComponent(name)
    }
}
