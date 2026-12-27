import Foundation
import iTunesLibrary
import MusicLibraryBridgeCore

/// Exports metadata from the local Music library, including synchronized cloud items.
/// Never downloads media or writes file locations or identifiers.
enum MusicLibrarySnapshot {
    static func export(to url: URL) throws {
        let library = try ITLibrary(apiVersion: "1.0")
        let tracks = library.allMediaItems.filter {
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map { item in
            let kind: SourceLocationKind
            switch item.locationType {
            case .file:
                kind = .file
            case .remote:
                kind = .remote
            default:
                kind = .unknown
            }
            let availability = classifyFileAvailability(
                kind: kind,
                location: item.location,
                fileExists: { FileManager.default.fileExists(atPath: $0.path) }
            )
            return LibraryTrack(
                title: item.title,
                album: item.album.title,
                artist: item.artist?.name,
                genre: item.genre,
                durationMs: item.totalTime > 0 ? Int(item.totalTime) : nil,
                isCloud: item.isCloud,
                fileAvailability: availability
            )
        }
        let snapshot = SnapshotBuilder.build(from: tracks)
        try SnapshotWriter.write(snapshot, to: url)
    }
}
