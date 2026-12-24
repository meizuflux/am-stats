import Foundation
import iTunesLibrary

/// Metadata exposed by the local Music library, including synchronized cloud items.
/// Never downloads media or writes file locations or identifiers.
enum MusicLibrarySnapshot {
    private struct Track: Encodable {
        let title: String
        let album: String?
        let artist: String?
        let genre: String?
        let durationMs: Int?
        let isCloud: Bool?
        let hasLocalFile: Bool?

        enum CodingKeys: String, CodingKey {
            case title, album, artist, genre, durationMs, isCloud, hasLocalFile
        }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(title, forKey: .title)
            try values.encode(album, forKey: .album)
            try values.encode(artist, forKey: .artist)
            try values.encode(genre, forKey: .genre)
            try values.encode(durationMs, forKey: .durationMs)
            try values.encode(isCloud, forKey: .isCloud)
            try values.encode(hasLocalFile, forKey: .hasLocalFile)
        }
    }
    private struct Snapshot: Encodable {
        let schemaVersion = 1
        let tracks: [Track]
    }

    static func export(to url: URL) throws {
        let library = try ITLibrary(apiVersion: "1.0")
        let tracks = library.allMediaItems.filter {
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map { item in
            let local: Bool?
            if item.locationType == .remote {
                local = false
            } else if item.locationType == .file, let location = item.location, location.isFileURL {
                local = FileManager.default.fileExists(atPath: location.path)
            } else {
                local = nil
            }
            return Track(
                title: item.title,
                album: item.album.title,
                artist: item.artist?.name,
                genre: item.genre,
                durationMs: item.totalTime > 0 ? Int(item.totalTime) : nil,
                isCloud: item.isCloud,
                hasLocalFile: local
            )
        }
        let data = try JSONEncoder().encode(Snapshot(tracks: tracks))
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
