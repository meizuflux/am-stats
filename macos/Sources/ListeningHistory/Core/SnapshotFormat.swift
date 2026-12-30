import CryptoKit
import Foundation

enum SnapshotFormat {
    struct Pointer: Codable {
        let id: UUID
    }
    struct Asset: Codable {
        let schemaVersion: Int
        let bytes: Int
        let through: String?
    }
    struct Manifest: Codable {
        let version: Int
        let id: UUID
        let generatedAt: Date
        let source: String
        let database: Asset?
    }

    static let version = 3
    // Identity of the export location, not a freshness check. --generate refreshes in-place changes.
    static func identity(_ input: URL) -> String {
        let path = input.standardizedFileURL.resolvingSymlinksInPath().path
        return Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
    }

    static func directory(in root: URL, id: UUID) -> URL {
        root.appendingPathComponent("snapshots/\(id.uuidString)", isDirectory: true)
    }
}
