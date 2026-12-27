import DuckDB
import Foundation

enum SnapshotValidator {
    private static func validateDatabase(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw ListeningDatabaseError.missingDatabase
        }
        let database = try ListeningDatabase.readOnlyDatabase(at: url)
        let connection = try database.connect()
        let version = try connection.query(
            "SELECT value FROM metadata WHERE key = 'schema_version'"
        )
        guard version.rowCount == 1,
              let rawVersion = version[0].cast(to: String.self)[0],
              rawVersion == "1" else {
            let found = version.rowCount == 1
                ? Int(version[0].cast(to: String.self)[0] ?? "") ?? -1
                : -1
            throw ListeningDatabaseError.unsupportedSchema(found)
        }
        let tableRows = try connection.query("""
            SELECT table_name FROM information_schema.tables
            WHERE table_schema = 'main'
            """)
        var tables = Set<String>()
        let names = tableRows[0].cast(to: String.self)
        for index in 0..<tableRows.rowCount {
            if let name = names[index] { tables.insert(name) }
        }
        guard ["metadata", "activity_duration", "daily_song_plays"].allSatisfy(tables.contains) else {
            throw ListeningDatabaseError.invalidDatabase
        }
    }

    static func isValid(_ url: URL) -> Bool {
        (try? validateDatabase(url)) != nil
    }

    static func errorMessage(for url: URL) -> String? {
        do {
            try validateDatabase(url)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
