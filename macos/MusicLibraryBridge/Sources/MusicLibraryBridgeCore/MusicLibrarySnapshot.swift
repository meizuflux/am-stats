import Foundation

/// A read-only snapshot of metadata from the local macOS Music library.
public struct MusicLibrarySnapshot: Equatable, Sendable, Codable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let tracks: [MusicTrack]

    public init(schemaVersion: Int = MusicLibrarySnapshot.currentSchemaVersion, tracks: [MusicTrack]) {
        self.schemaVersion = schemaVersion
        self.tracks = tracks
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case tracks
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
        self.tracks = try container.decode([MusicTrack].self, forKey: .tracks)
    }
}

/// One library track. Every key is always present in JSON; unavailable values are `null`.
public struct MusicTrack: Equatable, Sendable, Codable {
    public let title: String
    public let album: String?
    public let artist: String?
    public let genre: String?
    public let durationMs: Int?
    public let isCloud: Bool?
    public let hasLocalFile: Bool?

    public init(
        title: String,
        album: String? = nil,
        artist: String? = nil,
        genre: String? = nil,
        durationMs: Int? = nil,
        isCloud: Bool? = nil,
        hasLocalFile: Bool? = nil
    ) {
        self.title = title
        self.album = album
        self.artist = artist
        self.genre = genre
        self.durationMs = durationMs
        self.isCloud = isCloud
        self.hasLocalFile = hasLocalFile
    }

    private enum CodingKeys: String, CodingKey {
        case title, album, artist, genre, durationMs, isCloud, hasLocalFile
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.album = try container.decodeIfPresent(String.self, forKey: .album)
        self.artist = try container.decodeIfPresent(String.self, forKey: .artist)
        self.genre = try container.decodeIfPresent(String.self, forKey: .genre)
        self.durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs)
        self.isCloud = try container.decodeIfPresent(Bool.self, forKey: .isCloud)
        self.hasLocalFile = try container.decodeIfPresent(Bool.self, forKey: .hasLocalFile)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        // Encode optionals explicitly so every field appears, using null when unknown.
        try container.encode(album, forKey: .album)
        try container.encode(artist, forKey: .artist)
        try container.encode(genre, forKey: .genre)
        try container.encode(durationMs, forKey: .durationMs)
        try container.encode(isCloud, forKey: .isCloud)
        try container.encode(hasLocalFile, forKey: .hasLocalFile)
    }
}
