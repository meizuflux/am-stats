import CryptoKit
import Foundation

/// Hashed lookup keys for the private artwork manifest.
///
/// Raw album/artist/title/catalog strings are never stored in the manifest.
/// Normalization is intentionally conservative and mirrored by the Python
/// fallback (`analysis/artwork_fallback.py`) and the Swift `ArtworkStore`:
/// NFC normalization, lowercasing, whitespace collapse, and trimming.
public enum ArtworkKey {
    public static let versionPrefix = "artwork-key-v1"

    public static func normalize(_ value: String) -> String {
        let folded = value.precomposedStringWithCanonicalMapping.lowercased()
        let parts = folded.split(whereSeparator: { $0.isWhitespace })
        return parts.joined(separator: " ")
    }

    public static func hash(kind: String, parts: [String]) -> String {
        let joined = ([versionPrefix, kind] + parts).joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Returns a hashed key for normalized album + artist. Requires a non-empty album.
    public static func albumArtist(album: String?, artist: String?) -> String? {
        let normalizedAlbum = normalize(album ?? "")
        guard !normalizedAlbum.isEmpty else { return nil }
        return hash(kind: "albumArtist", parts: [normalizedAlbum, normalize(artist ?? "")])
    }

    /// Returns a hashed key for normalized title + artist. Requires a non-empty title.
    public static func titleArtist(title: String?, artist: String?) -> String? {
        let normalizedTitle = normalize(title ?? "")
        guard !normalizedTitle.isEmpty else { return nil }
        return hash(kind: "titleArtist", parts: [normalizedTitle, normalize(artist ?? "")])
    }

    /// Returns a hashed key for a catalog identifier.
    public static func catalogID(_ identifier: String?) -> String? {
        let normalized = normalize(identifier ?? "")
        guard !normalized.isEmpty else { return nil }
        return hash(kind: "catalogId", parts: [normalized])
    }
}

/// A private, local artwork manifest (schemaVersion 1).
public struct ArtworkManifest: Equatable, Sendable, Codable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let source: String
    public let entries: [ArtworkEntry]
    public let index: ArtworkIndex

    public init(
        schemaVersion: Int = ArtworkManifest.currentSchemaVersion,
        source: String,
        entries: [ArtworkEntry],
        index: ArtworkIndex
    ) {
        self.schemaVersion = schemaVersion
        self.source = source
        self.entries = entries
        self.index = index
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, source, entries, index
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion,
                in: container,
                debugDescription: "Unsupported schemaVersion"
            )
        }
        self.schemaVersion = version
        self.source = try container.decode(String.self, forKey: .source)
        self.entries = try container.decode([ArtworkEntry].self, forKey: .entries)
        self.index = try container.decode(ArtworkIndex.self, forKey: .index)
    }
}

public struct ArtworkEntry: Equatable, Sendable, Codable {
    public let id: String
    public let file: String
    public let contentHash: String
    public let source: String
    public let sourceFormat: String
    public let format: String
    public let byteSize: Int
    public let width: Int
    public let height: Int

    public init(
        id: String,
        file: String,
        contentHash: String,
        source: String,
        sourceFormat: String,
        format: String,
        byteSize: Int,
        width: Int,
        height: Int
    ) {
        self.id = id
        self.file = file
        self.contentHash = contentHash
        self.source = source
        self.sourceFormat = sourceFormat
        self.format = format
        self.byteSize = byteSize
        self.width = width
        self.height = height
    }
}

public struct ArtworkIndex: Equatable, Sendable, Codable {
    public let albumArtist: [String: String]
    public let titleArtist: [String: String]
    public let catalogId: [String: String]

    public init(
        albumArtist: [String: String] = [:],
        titleArtist: [String: String] = [:],
        catalogId: [String: String] = [:]
    ) {
        self.albumArtist = albumArtist
        self.titleArtist = titleArtist
        self.catalogId = catalogId
    }

    public static let empty = ArtworkIndex()
}
