import DuckDB
import Foundation

/// Lightweight Swift-side snapshot checks (`schema_version`, optional
/// `snapshot_id`, and core view readability). Full schema and conservation
/// validation runs once in Python during staging (`_validate_staged_connection`).
enum SnapshotValidator {
    private static func validateDatabase(
        _ url: URL,
        expectedSnapshotID: String? = nil
    ) throws -> Connection {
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
              rawVersion == String(ListeningDatabase.schemaVersion) else {
            let found = version.rowCount == 1
                ? Int(version[0].cast(to: String.self)[0] ?? "") ?? -1
                : -1
            throw ListeningDatabaseError.unsupportedSchema(found)
        }
        if let expectedSnapshotID {
            let snapshotRows = try connection.query(
                "SELECT value FROM metadata WHERE key = 'snapshot_id'"
            )
            guard snapshotRows.rowCount == 1,
                  let foundID = snapshotRows[0].cast(to: String.self)[0],
                  foundID == expectedSnapshotID else {
                throw ListeningDatabaseError.invalidDatabase
            }
        }
        let bounds = try connection.query(
            "SELECT schema_version FROM v_coverage_bounds LIMIT 1"
        )
        guard bounds.rowCount == 1,
              bounds[0].cast(to: String.self)[0] == String(ListeningDatabase.schemaVersion) else {
            throw ListeningDatabaseError.invalidDatabase
        }
        return connection
    }

    static func validateStaged(
        database: URL,
        in directory: URL,
        completedStages: Set<String> = [],
        expectedSnapshotID: String? = nil
    ) throws {
        guard FileManager.default.fileExists(atPath: database.path) else {
            throw ImportFailure.validationFailed("Missing staged listening database.")
        }
        do {
            let connection = try validateDatabase(
                database,
                expectedSnapshotID: expectedSnapshotID
            )
            if completedStages.contains("library_insights") {
                let summary = try connection.query(
                    "SELECT CAST(COUNT(*) AS BIGINT) FROM library_summary"
                )
                guard summary.rowCount == 1,
                      summary[0].cast(to: Int64.self)[0] == 1 else {
                    throw ImportFailure.validationFailed("Invalid staged Library tables.")
                }
            }
        } catch let failure as ImportFailure {
            throw failure
        } catch {
            throw ImportFailure.validationFailed("Invalid staged listening database.")
        }
    }

    static func validate(_ url: URL, expectedSnapshotID: String? = nil) throws {
        if let message = errorMessage(for: url, expectedSnapshotID: expectedSnapshotID) {
            throw ImportFailure.validationFailed(message)
        }
    }

    static func isValid(_ url: URL, expectedSnapshotID: String? = nil) -> Bool {
        (try? validateDatabase(url, expectedSnapshotID: expectedSnapshotID)) != nil
    }

    static func errorMessage(for url: URL, expectedSnapshotID: String? = nil) -> String? {
        do {
            _ = try validateDatabase(url, expectedSnapshotID: expectedSnapshotID)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
