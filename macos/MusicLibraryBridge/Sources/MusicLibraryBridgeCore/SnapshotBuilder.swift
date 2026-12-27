import Foundation

public enum SourceLocationKind: Equatable, Sendable {
    case file
    case remote
    case url
    case unknown
}

public enum FileAvailability: Equatable, Sendable {
    case local
    case notLocal
    case unknown
}

public func classifyFileAvailability(
    kind: SourceLocationKind,
    location: URL?,
    fileExists: (URL) -> Bool
) -> FileAvailability {
    switch kind {
    case .remote:
        return .notLocal
    case .file:
        guard let location, location.isFileURL else { return .unknown }
        return fileExists(location) ? .local : .notLocal
    case .url, .unknown:
        return .unknown
    }
}

public struct LibraryTrack: Equatable, Sendable {
    public let title: String
    public let album: String?
    public let artist: String?
    public let genre: String?
    public let durationMs: Int?
    public let isCloud: Bool?
    public let fileAvailability: FileAvailability

    public init(
        title: String,
        album: String? = nil,
        artist: String? = nil,
        genre: String? = nil,
        durationMs: Int? = nil,
        isCloud: Bool? = nil,
        fileAvailability: FileAvailability = .unknown
    ) {
        self.title = title
        self.album = album
        self.artist = artist
        self.genre = genre
        self.durationMs = durationMs
        self.isCloud = isCloud
        self.fileAvailability = fileAvailability
    }
}

public enum SnapshotBuilder {
    public static func build(from tracks: [LibraryTrack]) -> MusicLibrarySnapshot {
        MusicLibrarySnapshot(tracks: tracks.map { track in
            let hasLocalFile: Bool?
            switch track.fileAvailability {
            case .local:
                hasLocalFile = true
            case .notLocal:
                hasLocalFile = false
            case .unknown:
                hasLocalFile = nil
            }
            let duration = track.durationMs.flatMap { $0 > 0 ? $0 : nil }
            return MusicTrack(
                title: track.title,
                album: optionalText(track.album),
                artist: optionalText(track.artist),
                genre: optionalText(track.genre),
                durationMs: duration,
                isCloud: track.isCloud,
                hasLocalFile: hasLocalFile
            )
        })
    }

    private static func optionalText(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }
}
