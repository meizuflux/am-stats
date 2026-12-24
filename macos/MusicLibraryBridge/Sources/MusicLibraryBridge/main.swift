import Foundation
import iTunesLibrary
import MusicLibraryBridgeCore

private func locationKind(_ type: ITLibMediaItemLocationType) -> SourceLocationKind {
    // URL streams and any future/unknown types stay unknown instead of guessed.
    if type == .file { return .file }
    if type == .remote { return .remote }
    return .unknown
}

private func libraryTrack(from item: ITLibMediaItem) -> LibraryTrack {
    let availability = classifyFileAvailability(
        kind: locationKind(item.locationType),
        location: item.location,
        fileExists: { FileManager.default.fileExists(atPath: $0.path) }
    )
    let durationMs = item.totalTime > 0 ? Int(item.totalTime) : nil
    return LibraryTrack(
        title: item.title,
        album: item.album.title,
        artist: item.artist?.name,
        genre: item.genre,
        durationMs: durationMs,
        isCloud: item.isCloud,
        fileAvailability: availability
    )
}

private func printAggregateSummary(_ snapshot: MusicLibrarySnapshot) {
    let cloud = snapshot.tracks.filter { $0.isCloud == true }.count
    let local = snapshot.tracks.filter { $0.hasLocalFile == true }.count
    let unknown = snapshot.tracks.filter { $0.hasLocalFile == nil }.count
    print("Exported \(snapshot.tracks.count) tracks: \(cloud) cloud, \(local) local, \(unknown) unknown file availability.")
}

private func runExport() -> Int32 {
    // Loading the library is read-only; no download or playback is requested.
    let library: ITLibrary
    do {
        library = try ITLibrary(apiVersion: "1.0")
    } catch {
        // Do not print the underlying error: it can contain local database paths.
        FileHandle.standardError.write(Data("Unable to read the Music library. Check that Music is available for this user.\n".utf8))
        return 1
    }

    let tracks = library.allMediaItems.map(libraryTrack(from:))
    let snapshot = SnapshotBuilder.build(from: tracks)
    let destination = URL(fileURLWithPath: ExportArguments.defaultOutputRelativePath)
    do {
        try SnapshotWriter.write(snapshot, to: destination)
    } catch {
        FileHandle.standardError.write(Data("Unable to write the snapshot atomically. No partial snapshot was kept.\n".utf8))
        return 1
    }
    printAggregateSummary(snapshot)
    return 0
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch ExportArguments.parse(arguments) {
case .help:
    print(ExportArguments.usage)
    exit(0)
case .usageError(let message):
    FileHandle.standardError.write(Data((message + "\n" + ExportArguments.usage + "\n").utf8))
    exit(2)
case .export:
    exit(runExport())
}
