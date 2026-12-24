import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MusicLibraryBridgeCore

// Synthetic fixtures only: no real Music library, media files, or network.

private func syntheticPNG(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    precondition(CGImageDestinationFinalize(destination))
    return output as Data
}

private func temporaryDirectory(_ name: String = "local-artwork-tests") -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
}

private func writeFile(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try data.write(to: url)
}

private func mode(_ url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
}

@Test func argumentsAcceptMediaDirectory() {
    #expect(
        ExportArguments.parse(["--export-artwork", "--media-dir", "/tmp/example"])
            == .exportArtwork(mediaDirectory: "/tmp/example")
    )
    #expect(
        ExportArguments.parse(["--export-artwork", "--media-dir", "  "])
            != .exportArtwork(mediaDirectory: "  ")
    )
    guard case .usageError = ExportArguments.parse(["--export-artwork", "--bogus"]) else {
        Issue.record("Expected usage error for unknown artwork option")
        return
    }
    guard case .usageError = ExportArguments.parse(["--export-artwork", "--media-dir"]) else {
        Issue.record("Expected usage error for missing media-dir value")
        return
    }
}

@Test func scannerHandlesArtworkSkipsDedupeLoopsAndDownscale() throws {
    let root = temporaryDirectory()
    let media = root.appendingPathComponent("media", isDirectory: true)
    let locked = media.appendingPathComponent("locked", isDirectory: true)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        do {
            try FileManager.default.removeItem(at: root)
        } catch {
            Issue.record("Failed to remove temporary directory: \(error)")
        }
    }
    let red = syntheticPNG(width: 1024, height: 2048, red: 0.8, green: 0.1, blue: 0.1)
    let blue = syntheticPNG(width: 64, height: 64, red: 0.1, green: 0.2, blue: 0.9)

    try writeFile(Data([0x01]), to: media.appendingPathComponent("a/song.m4a"))
    try writeFile(Data([0x01]), to: media.appendingPathComponent("a/dup.mp3"))
    try writeFile(Data([0x01]), to: media.appendingPathComponent("b/blue.flac"))
    try writeFile(Data(), to: media.appendingPathComponent("b/zero.wav"))
    try writeFile(Data(repeating: 0x41, count: 4096), to: media.appendingPathComponent("b/huge.aiff"))
    try writeFile(Data([0x01]), to: media.appendingPathComponent("b/notes.txt"))
    try writeFile(Data([0x01]), to: media.appendingPathComponent("b/noart.m4a"))
    try writeFile(Data([0x01]), to: media.appendingPathComponent("b/corrupt.m4a"))
    try writeFile(Data([0x01]), to: media.appendingPathComponent("b/unreadable.m4a"))
    try writeFile(Data([0x01]), to: locked.appendingPathComponent("hidden.m4a"))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

    // Symlink loops and symlinked files must be skipped, not followed.
    try FileManager.default.createSymbolicLink(
        at: media.appendingPathComponent("a/loop"),
        withDestinationURL: media
    )
    try FileManager.default.createSymbolicLink(
        at: media.appendingPathComponent("b/link.m4a"),
        withDestinationURL: media.appendingPathComponent("a/song.m4a")
    )

    let extractor: LocalMediaScanner.ArtworkExtractor = { url in
        switch url.lastPathComponent {
        case "song.m4a", "dup.mp3":
            return LocalMediaArtwork(
                title: url.lastPathComponent == "song.m4a" ? "Song One" : "Song Duplicate",
                album: "Example Album",
                artist: "The Artist",
                imageData: red,
                sourceFormat: "png"
            )
        case "blue.flac":
            return LocalMediaArtwork(
                title: "Blue Song",
                album: "Blue Album",
                artist: "The Artist",
                catalogIds: ["987654"],
                imageData: blue,
                sourceFormat: "png"
            )
        case "corrupt.m4a":
            return LocalMediaArtwork(title: "Broken", imageData: Data([0x01, 0x02, 0x03]))
        case "unreadable.m4a":
            throw NSError(domain: "test", code: 13)
        default:
            return nil
        }
    }

    let result = LocalMediaScanner.scan(directory: media, maxFileSize: 1024, extractor: extractor)
    let stats = result.stats
    #expect(stats.filesScanned == 8)
    #expect(stats.withArtwork == 4)
    #expect(stats.skippedZeroByte == 1)
    #expect(stats.skippedTooLarge == 1)
    #expect(stats.skippedNoArtwork == 1)
    #expect(stats.unreadableFiles == 1)
    #expect(stats.unsupportedFiles == 1)
    #expect(stats.symlinksSkipped == 2)
    #expect(stats.permissionErrors == 1)
    #expect(result.items.count == 4)

    let output = root.appendingPathComponent("artwork", isDirectory: true)
    let exportStats = try ArtworkExporter.export(
        items: result.items,
        to: output,
        mergeExistingManifest: true
    )
    #expect(exportStats.itemsQueried == 4)
    #expect(exportStats.itemsWithArtwork == 4)
    #expect(exportStats.itemsExported == 3)
    #expect(exportStats.failed == 1)
    #expect(exportStats.imagesWritten == 2)
    #expect(exportStats.mergedEntries == 2)
    #expect(try mode(output) & 0o777 == 0o700)
    #expect(try mode(output.appendingPathComponent("images")) & 0o777 == 0o700)
    #expect(try mode(output.appendingPathComponent("manifest.json")) & 0o777 == 0o600)

    let manifestData = try Data(contentsOf: output.appendingPathComponent("manifest.json"))
    let manifest = try JSONDecoder().decode(ArtworkManifest.self, from: manifestData)
    #expect(manifest.entries.count == 2)
    let manifestText = String(decoding: manifestData, as: UTF8.self)
    for privateValue in ["Song One", "Song Duplicate", "Blue Song", "Example Album", "The Artist", "987654", "song.m4a"] {
        #expect(!manifestText.contains(privateValue))
    }
    // 1024x2048 source is downscaled to fit 512px on the longest side.
    #expect(manifest.entries.contains { $0.width == 256 && $0.height == 512 })
    #expect(manifest.entries.allSatisfy { $0.width <= 512 && $0.height <= 512 })
    for entry in manifest.entries {
        let imageURL = output.appendingPathComponent(entry.file)
        #expect(try mode(imageURL) & 0o777 == 0o600)
        let bytes = try Data(contentsOf: imageURL)
        #expect(ArtworkExporter.detectFormat(bytes) == "jpeg")
        #expect(ArtworkExporter.contentHash(bytes) == entry.contentHash)
    }
    let albumKey = try #require(ArtworkKey.albumArtist(album: "Example Album", artist: "The Artist"))
    let duplicateTitle = try #require(ArtworkKey.titleArtist(title: "Song Duplicate", artist: "The Artist"))
    #expect(manifest.index.albumArtist[albumKey] != nil)
    #expect(manifest.index.titleArtist[duplicateTitle] == manifest.index.albumArtist[albumKey])
    let catalogKey = try #require(ArtworkKey.catalogID("987654"))
    #expect(manifest.index.catalogId[catalogKey] != nil)
}

@Test func scannerIgnoresSymlinkRootLoopsWithoutHanging() throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let media = root.appendingPathComponent("media", isDirectory: true)
    try writeFile(Data([0x01]), to: media.appendingPathComponent("x.m4a"))
    try FileManager.default.createSymbolicLink(
        at: media.appendingPathComponent("self"),
        withDestinationURL: media
    )
    let result = LocalMediaScanner.scan(directory: media) { _ in nil }
    #expect(result.stats.filesScanned == 1)
    #expect(result.stats.symlinksSkipped == 1)
    #expect(result.stats.directoriesVisited == 1)
    #expect(result.stats.skippedNoArtwork == 1)
}

@Test func manifestMergePreservesExistingWinsConflictsAndFillsMissing() throws {
    let root = temporaryDirectory("artwork-merge-tests")
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("artwork", isDirectory: true)
    let images = output.appendingPathComponent("images", isDirectory: true)
    try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)

    let oldID = String(repeating: "a", count: 64)
    let oldFile = "images/\(oldID).jpg"
    let oldImageData = Data([0xFF, 0xD8, 0xFF, 0x01])
    try oldImageData.write(to: output.appendingPathComponent(oldFile))
    let oldAlbumKey = try #require(ArtworkKey.albumArtist(album: "Example Album", artist: "The Artist"))
    let oldTitleKey = try #require(ArtworkKey.titleArtist(title: "Existing Song", artist: "The Artist"))
    let existing = ArtworkManifest(
        source: "local-music-library",
        entries: [
            ArtworkEntry(
                id: oldID,
                file: oldFile,
                contentHash: oldID,
                source: "music-library",
                sourceFormat: "png",
                format: "jpeg",
                byteSize: oldImageData.count,
                width: 512,
                height: 512
            )
        ],
        index: ArtworkIndex(
            albumArtist: [oldAlbumKey: oldID],
            titleArtist: [oldTitleKey: oldID],
            catalogId: [:]
        )
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(existing).write(to: output.appendingPathComponent("manifest.json"))

    let incomingImage = syntheticPNG(width: 128, height: 128, red: 0.2, green: 0.7, blue: 0.3)
    let items = [
        // Conflicts on albumArtist key: existing must win.
        ArtworkSourceItem(
            title: "New Song Same Album",
            album: "Example Album",
            artist: "The Artist",
            imageData: incomingImage,
            source: "embedded-media-file",
            sourceFormat: "png"
        ),
        // Fills missing titleArtist key and adds a new entry.
        ArtworkSourceItem(
            title: "Fresh Song",
            album: "Fresh Album",
            artist: "New Artist",
            imageData: incomingImage,
            source: "embedded-media-file",
            sourceFormat: "png"
        )
    ]
    let stats = try ArtworkExporter.export(
        items: items,
        to: output,
        sourceLabel: "local-music-library",
        mergeExistingManifest: true
    )
    #expect(stats.existingEntriesKept == 1)
    #expect(stats.mergedEntries == 2)
    #expect(stats.imagesWritten == 1)
    #expect(stats.existingManifestCorrupt == false)

    let mergedData = try Data(contentsOf: output.appendingPathComponent("manifest.json"))
    let merged = try JSONDecoder().decode(ArtworkManifest.self, from: mergedData)
    #expect(merged.entries.count == 2)
    #expect(merged.entries.contains { $0.id == oldID && $0.source == "music-library" })
    #expect(merged.source == "local-music-library")
    #expect(merged.index.albumArtist[oldAlbumKey] == oldID)
    #expect(merged.index.titleArtist[oldTitleKey] == oldID)

    let freshAlbumKey = try #require(ArtworkKey.albumArtist(album: "Fresh Album", artist: "New Artist"))
    let freshTitleKey = try #require(ArtworkKey.titleArtist(title: "Fresh Song", artist: "New Artist"))
    let freshID = try #require(merged.index.albumArtist[freshAlbumKey])
    #expect(freshID != oldID)
    #expect(merged.index.titleArtist[freshTitleKey] == freshID)
    #expect(merged.entries.contains { $0.id == freshID })
    #expect(try Data(contentsOf: output.appendingPathComponent(oldFile)) == oldImageData)
    #expect(try mode(output.appendingPathComponent("manifest.json")) & 0o777 == 0o600)
    #expect(try mode(output.appendingPathComponent("images/\(freshID).jpg")) & 0o777 == 0o600)

    let mergedText = String(decoding: mergedData, as: UTF8.self)
    for privateValue in ["Existing Song", "New Song Same Album", "Fresh Song", "Example Album", "Fresh Album", "New Artist"] {
        #expect(!mergedText.contains(privateValue))
    }
}

@Test func corruptExistingManifestIsBackedUpAndRebuilt() throws {
    let root = temporaryDirectory("artwork-corrupt-tests")
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("artwork", isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let corrupt = Data("not-json-private-garbage".utf8)
    try corrupt.write(to: output.appendingPathComponent("manifest.json"))

    let image = syntheticPNG(width: 32, height: 32, red: 0.4, green: 0.4, blue: 0.4)
    let item = ArtworkSourceItem(
        title: "Recovered Song",
        album: "Recovered Album",
        artist: "Artist",
        imageData: image,
        source: "embedded-media-file",
        sourceFormat: "png"
    )
    let stats = try ArtworkExporter.export(items: [item], to: output, mergeExistingManifest: true)
    #expect(stats.existingManifestCorrupt)
    #expect(stats.existingEntriesKept == 0)
    #expect(stats.mergedEntries == 1)

    let backupURL = output.appendingPathComponent("manifest.json.corrupt")
    #expect(try Data(contentsOf: backupURL) == corrupt)
    #expect(try mode(backupURL) & 0o777 == 0o600)
    let manifest = try JSONDecoder().decode(
        ArtworkManifest.self,
        from: Data(contentsOf: output.appendingPathComponent("manifest.json"))
    )
    #expect(manifest.entries.count == 1)
    let text = String(decoding: try Data(contentsOf: output.appendingPathComponent("manifest.json")), as: UTF8.self)
    #expect(!text.contains("Recovered Song"))
}

@Test func mergerKeepsExistingEntryForDuplicateIDAndIndexesDeterministically() {
    let id = String(repeating: "b", count: 64)
    let existingEntry = ArtworkEntry(
        id: id, file: "images/\(id).jpg", contentHash: id,
        source: "music-library", sourceFormat: "jpeg", format: "jpeg",
        byteSize: 10, width: 512, height: 512
    )
    let incomingEntry = ArtworkEntry(
        id: id, file: "images/\(id).jpg", contentHash: id,
        source: "embedded-media-file", sourceFormat: "jpeg", format: "jpeg",
        byteSize: 20, width: 256, height: 256
    )
    let key = ArtworkKey.hash(kind: "titleArtist", parts: ["song", "artist"])
    let catalog = ArtworkKey.hash(kind: "catalogId", parts: ["123"])
    let existing = ArtworkManifest(
        source: "existing-source",
        entries: [existingEntry],
        index: ArtworkIndex(titleArtist: [key: id])
    )
    let incoming = ArtworkManifest(
        source: "incoming-source",
        entries: [incomingEntry],
        index: ArtworkIndex(titleArtist: [key: id], catalogId: [catalog: id])
    )
    let result = ArtworkManifestMerger.merge(existing: existing, incoming: incoming)
    #expect(result.manifest.source == "existing-source")
    #expect(result.manifest.entries == [existingEntry])
    #expect(result.manifest.index.titleArtist[key] == id)
    #expect(result.manifest.index.catalogId[catalog] == id)
    #expect(result.stats.existingEntriesKept == 1)
    #expect(result.stats.newEntriesAdded == 0)
    #expect(result.stats.newKeysAdded == 1)

    let fresh = ArtworkManifestMerger.merge(existing: nil, incoming: incoming)
    #expect(fresh.manifest == incoming)
    #expect(fresh.stats.newEntriesAdded == 1)
    #expect(fresh.stats.newKeysAdded == 2)
}

@Test func avFoundationExtractorHandlesNonMediaGracefully() throws {
    let root = temporaryDirectory("av-extractor-tests")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let bogus = root.appendingPathComponent("bogus.m4a")
    try Data("not-an-audio-file".utf8).write(to: bogus)
    let extracted = try? AVFoundationMediaExtractor.extract(from: bogus)
    #expect(extracted == nil)
}
