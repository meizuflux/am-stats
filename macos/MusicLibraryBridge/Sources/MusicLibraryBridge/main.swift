import AVFoundation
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

private func sourceFormatName(_ format: ITLibArtworkFormat) -> String {
    switch format.rawValue {
    case 1: return "bitmap"
    case 2: return "jpeg"
    case 3: return "jpeg2000"
    case 4: return "gif"
    case 5: return "png"
    case 6: return "bmp"
    case 7: return "tiff"
    case 8: return "pict"
    default: return "unknown"
    }
}

/// Reads embedded artwork from a local media file with AVFoundation when the
/// Music library does not expose artwork for an item.
private func embeddedArtworkData(from url: URL) -> Data? {
    let asset = AVURLAsset(url: url)
    for item in asset.commonMetadata {
        if item.commonKey?.rawValue == "artwork", let data = item.value as? Data, !data.isEmpty {
            return data
        }
    }
    return nil
}

private func artworkSourceItem(from item: ITLibMediaItem) -> ArtworkSourceItem? {
    var imageData: Data?
    var source = "music-library"
    var sourceFormat = "unknown"

    if let artwork = item.artwork, let data = artwork.imageData, !data.isEmpty {
        imageData = data
        sourceFormat = sourceFormatName(artwork.imageDataFormat)
    } else if item.locationType == .file,
              let location = item.location,
              location.isFileURL,
              FileManager.default.fileExists(atPath: location.path),
              let data = embeddedArtworkData(from: location) {
        imageData = data
        source = "embedded-media-file"
        sourceFormat = ArtworkExporter.detectFormat(data)
    }

    guard let imageData else { return nil }
    return ArtworkSourceItem(
        title: item.title,
        album: item.album.title,
        artist: item.artist?.name,
        catalogIds: [],
        imageData: imageData,
        source: source,
        sourceFormat: sourceFormat
    )
}

private func artworkSummaryLine(_ stats: ArtworkExportStats, local: LocalMediaScanStats, mediaScanned: Bool) -> String {
    let corrupt = stats.existingManifestCorrupt ? "true" : "false"
    return "Artwork export: itemsQueried=\(stats.itemsQueried) hasArtwork=\(stats.itemsWithArtwork) exported=\(stats.itemsExported) imagesWritten=\(stats.imagesWritten) keysIndexed=\(stats.keysIndexed) failed=\(stats.failed) skippedWithoutMetadata=\(stats.skippedWithoutMetadata) mediaScanned=\(mediaScanned) filesScanned=\(local.filesScanned) withArtwork=\(local.withArtwork) unsupportedFiles=\(local.unsupportedFiles) symlinksSkipped=\(local.symlinksSkipped) skippedZeroByte=\(local.skippedZeroByte) skippedTooLarge=\(local.skippedTooLarge) skippedNoArtwork=\(local.skippedNoArtwork) unreadableFiles=\(local.unreadableFiles) permissionErrors=\(local.permissionErrors) mergedEntries=\(stats.mergedEntries) mergedKeys=\(stats.mergedKeys) existingEntriesKept=\(stats.existingEntriesKept) existingManifestCorrupt=\(corrupt)."
}

private func printUnavailableArtworkSummary(local: LocalMediaScanStats = LocalMediaScanStats(), mediaScanned: Bool = false) {
    var empty = ArtworkExportStats()
    empty.mergedEntries = 0
    empty.mergedKeys = 0
    let suffix = mediaScanned ? "" : " (local Music library and local media unavailable)"
    print(artworkSummaryLine(empty, local: local, mediaScanned: mediaScanned) + suffix)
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

private func runExportArtwork(mediaDirectory explicitMediaDirectory: String?) -> Int32 {
    // Reading the library and its artwork is read-only; no download is requested.
    var libraryAvailable = true
    var sources: [ArtworkSourceItem] = []
    var libraryItemCount = 0
    do {
        let library = try ITLibrary(apiVersion: "1.0")
        let items = library.allMediaItems
        libraryItemCount = items.count
        sources.reserveCapacity(items.count)
        for item in items {
            if let source = artworkSourceItem(from: item) {
                sources.append(source)
            }
        }
    } catch {
        // Do not print the underlying error: it can contain local database paths.
        libraryAvailable = false
    }

    // Local media embedded-artwork fallback. Explicit --media-dir must exist;
    // the default directory is used only when present.
    var localStats = LocalMediaScanStats()
    var mediaScanned = false
    let fileManager = FileManager.default
    let mediaURL: URL?
    if let explicitMediaDirectory {
        let expanded = (explicitMediaDirectory as NSString).expandingTildeInPath
        mediaURL = URL(fileURLWithPath: expanded, isDirectory: true)
        var isDirectory: ObjCBool = false
        if !fileManager.fileExists(atPath: mediaURL!.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            printUnavailableArtworkSummary(local: localStats, mediaScanned: false)
            FileHandle.standardError.write(Data("Local media directory is missing or not a directory. Nothing was written.\n".utf8))
            return 1
        }
    } else {
        let defaultPath = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(ExportArguments.defaultMediaDirectoryRelativeToHome, isDirectory: true).path
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: defaultPath, isDirectory: &isDirectory), isDirectory.boolValue {
            mediaURL = URL(fileURLWithPath: defaultPath, isDirectory: true)
        } else {
            mediaURL = nil
        }
    }

    if let mediaURL {
        mediaScanned = true
        let result = LocalMediaScanner.scan(directory: mediaURL)
        localStats = result.stats
        sources.append(contentsOf: result.items)
        if localStats.directoriesVisited == 0 {
            printUnavailableArtworkSummary(local: localStats, mediaScanned: true)
            FileHandle.standardError.write(Data("Unable to read the local media directory. Check permissions. Nothing was written.\n".utf8))
            return 1
        }
    } else if !libraryAvailable {
        printUnavailableArtworkSummary()
        FileHandle.standardError.write(Data("Unable to read artwork from the local Music library. Check Media & Apple Music permission or iTunesLibrary helper availability. Nothing was written.\n".utf8))
        return 1
    }

    let destination = URL(
        fileURLWithPath: ExportArguments.defaultArtworkOutputRelativePath,
        isDirectory: true
    )
    do {
        let stats = try ArtworkExporter.export(
            items: sources,
            to: destination,
            mergeExistingManifest: true
        )
        var summary = stats
        summary.itemsQueried = libraryItemCount + localStats.filesScanned
        summary.skippedWithoutMetadata = max(0, summary.itemsQueried - summary.itemsWithArtwork)
        print(artworkSummaryLine(summary, local: localStats, mediaScanned: mediaScanned))
        if !libraryAvailable {
            FileHandle.standardError.write(Data("Local Music library unavailable; used local media fallback.\n".utf8))
        }
        return 0
    } catch {
        printUnavailableArtworkSummary(local: localStats, mediaScanned: mediaScanned)
        FileHandle.standardError.write(Data("Unable to write the artwork export atomically. No partial manifest was kept.\n".utf8))
        return 1
    }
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
case .exportArtwork(let mediaDirectory):
    exit(runExportArtwork(mediaDirectory: mediaDirectory))
}
