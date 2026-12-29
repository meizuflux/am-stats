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

    static let optionalReports = ["replay", "insights", "statistics", "song_behavior", "eras", "topography", "discovery"]
    static let allReports = optionalReports
    static let version = 3

    static func expectedReportSchemaVersion(for name: String) -> Int {
        name == "song_behavior" ? 2 : 1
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
