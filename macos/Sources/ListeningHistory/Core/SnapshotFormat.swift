import CryptoKit
import Foundation

enum SnapshotFormat {
    struct Pointer: Codable {
        let id: UUID
    }
    struct Report: Codable {
        let schemaVersion: Int
        let bytes: Int
        let through: String?
    }
    struct Manifest: Codable {
        let version: Int
        let id: UUID
        let generatedAt: Date
        let source: String
        let reports: [String: Report]
        let database: Report?
    }

    /// Legacy JSON reports accepted when validating historical v3 manifests on disk.
    /// Current imports store all data in `listening.duckdb` and write `reports: {}`.
    static let allReports = ["library_insights"]
    static let version = 3

    static func expectedReportSchemaVersion(for name: String) -> Int {
        1
    }
    // Identity of the export location, not a freshness check. --generate refreshes in-place changes.
    static func identity(_ input: URL) -> String {
        let path = input.standardizedFileURL.resolvingSymlinksInPath().path
        return Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
    }

    static func directory(in root: URL, id: UUID) -> URL {
        root.appendingPathComponent("snapshots/\(id.uuidString)", isDirectory: true)
    }
}
