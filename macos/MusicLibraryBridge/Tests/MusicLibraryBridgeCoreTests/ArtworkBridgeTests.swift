import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MusicLibraryBridgeCore

// Synthetic fixtures only: no real Music library, artwork, or network access.

private func makePNG(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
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

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("artwork-bridge-tests-\(UUID().uuidString)", isDirectory: true)
}

private func posixPermissions(_ url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
}

@Test func artworkKeyNormalizationMatchesDocumentedVectors() {
    #expect(ArtworkKey.normalize("  Example \t  Album \n") == "example album")
    #expect(ArtworkKey.albumArtist(album: "  ", artist: "Artist") == nil)
    #expect(ArtworkKey.titleArtist(title: "", artist: "Artist") == nil)
    #expect(ArtworkKey.catalogID("   ") == nil)

    #expect(
        ArtworkKey.albumArtist(album: "  Example   Album ", artist: "The Artist")
            == "6447ea2e5ea8ca95c02a33daca7c7c36f8d94bfa2e5bbf43e99e238ea4cee075"
    )
    #expect(
        ArtworkKey.titleArtist(title: "Song One", artist: "The Artist")
            == "91e351f71e8a84d174188b442e9c20c70d2ac01b36b0dd9b9abe91768a7b3c17"
    )
    #expect(
        ArtworkKey.catalogID("123456")
            == "a2d352ee22051d0e2dd9fcae101101c2cd23f75fef8266570d9350745aeec429"
    )
}

@Test func argumentsAcceptExplicitArtworkExport() {
    #expect(ExportArguments.parse(["--export-artwork"]) == .exportArtwork(mediaDirectory: nil))
    #expect(ExportArguments.parse(["--export"]) == .export)
    #expect(ExportArguments.defaultArtworkOutputRelativePath == "analysis/local/artwork")
    guard case .usageError = ExportArguments.parse([]) else {
        Issue.record("Expected usage error without flags")
        return
    }
}

@Test func exporterWritesPrivateThumbnailsAndHashedOnlyManifest() throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("artwork", isDirectory: true)

    let red = makePNG(width: 1024, height: 768, red: 0.8, green: 0.2, blue: 0.1)
    let blue = makePNG(width: 600, height: 600, red: 0.1, green: 0.2, blue: 0.9)
    let items = [
        ArtworkSourceItem(
            title: "Song One",
            album: "Example Album",
            artist: "The Artist",
            imageData: red,
            source: "music-library",
            sourceFormat: "png"
        ),
        ArtworkSourceItem(
            title: "Song Two",
            album: "Another Album",
            artist: "The Artist",
            imageData: blue,
            source: "music-library",
            sourceFormat: "png"
        ),
        ArtworkSourceItem(
            title: "Song Three",
            album: "Example Album Two",
            artist: "The Artist",
            catalogIds: ["123456"],
            imageData: red,
            source: "music-library",
            sourceFormat: "png"
        )
    ]

    let stats = try ArtworkExporter.export(items: items, to: output)
    #expect(stats.itemsQueried == 3)
    #expect(stats.itemsWithArtwork == 3)
    #expect(stats.itemsExported == 3)
    #expect(stats.imagesWritten == 2)
    #expect(stats.failed == 0)
    #expect(stats.keysIndexed == 7)

    var isDirectory: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: output.path, isDirectory: &isDirectory))
    #expect(isDirectory.boolValue)
    let dirMode = try #require(FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? NSNumber)
    #expect(dirMode.intValue & 0o777 == 0o700)
    let imagesDir = output.appendingPathComponent("images", isDirectory: true)
    let imagesMode = try #require(FileManager.default.attributesOfItem(atPath: imagesDir.path)[.posixPermissions] as? NSNumber)
    #expect(imagesMode.intValue & 0o777 == 0o700)

    let manifestURL = output.appendingPathComponent("manifest.json")
    let manifestMode = try #require(FileManager.default.attributesOfItem(atPath: manifestURL.path)[.posixPermissions] as? NSNumber)
    #expect(manifestMode.intValue & 0o777 == 0o600)
    let manifestData = try Data(contentsOf: manifestURL)
    let manifest = try JSONDecoder().decode(ArtworkManifest.self, from: manifestData)
    #expect(manifest.schemaVersion == 1)
    #expect(manifest.source == "local-music-library")
    #expect(manifest.entries.count == 2)

    let manifestText = String(decoding: manifestData, as: UTF8.self)
    for privateValue in ["Song One", "Song Two", "Example Album", "The Artist", "123456"] {
        #expect(!manifestText.contains(privateValue))
    }

    for entry in manifest.entries {
        #expect(entry.id == entry.contentHash)
        #expect(entry.id.count == 64)
        #expect(entry.file == "images/\(entry.id).jpg")
        #expect(entry.format == "jpeg")
        #expect(entry.sourceFormat == "png")
        #expect(entry.width <= 512 && entry.height <= 512)
        let imageURL = output.appendingPathComponent(entry.file)
        let imageData = try Data(contentsOf: imageURL)
        #expect(imageData.count == entry.byteSize)
        #expect(ArtworkExporter.detectFormat(imageData) == "jpeg")
        #expect(ArtworkExporter.contentHash(imageData) == entry.contentHash)
        let imageMode = try #require(FileManager.default.attributesOfItem(atPath: imageURL.path)[.posixPermissions] as? NSNumber)
        #expect(imageMode.intValue & 0o777 == 0o600)
    }

    // The 1024x768 source is scaled to fit 512px on the long side, preserving aspect ratio.
    let redBytes = try ArtworkExporter.makeThumbnail(from: red, maxPixel: 512)
    #expect(redBytes?.width == 512)
    #expect(redBytes?.height == 384)
    #expect(manifest.entries.contains { $0.width == 512 && $0.height == 384 })

    let albumKey = try #require(ArtworkKey.albumArtist(album: "Example Album", artist: "The Artist"))
    let albumEntryID = try #require(manifest.index.albumArtist[albumKey])
    let albumEntry = try #require(manifest.entries.first { $0.id == albumEntryID })
    #expect(albumEntry.width == 512 && albumEntry.height == 384)

    let keyTwo = try #require(ArtworkKey.albumArtist(album: "Example Album Two", artist: "The Artist"))
    #expect(manifest.index.albumArtist[keyTwo] == albumEntryID)

    let titleKey = try #require(ArtworkKey.titleArtist(title: "Song Two", artist: "The Artist"))
    let blueEntryID = try #require(manifest.index.titleArtist[titleKey])
    #expect(blueEntryID != albumEntryID)
    let blueEntry = try #require(manifest.entries.first { $0.id == blueEntryID })
    #expect(blueEntry.width == 512 && blueEntry.height == 512)

    let catalogKey = try #require(ArtworkKey.catalogID("123456"))
    #expect(manifest.index.catalogId[catalogKey] == albumEntryID)
}

@Test func ensurePrivateDirectoryHardensExistingDirectories() throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("artwork", isDirectory: true)
    let images = output.appendingPathComponent("images", isDirectory: true)
    try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: output.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: images.path)
    #expect(try posixPermissions(output) & 0o777 == 0o755)
    #expect(try posixPermissions(images) & 0o777 == 0o755)

    try ArtworkExporter.ensurePrivateDirectory(output)
    #expect(try posixPermissions(output) & 0o777 == 0o700)
    #expect(try posixPermissions(images) & 0o777 == 0o755)

    // Export also hardens pre-existing output and images directories.
    _ = try ArtworkExporter.export(items: [], to: output)
    #expect(try posixPermissions(output) & 0o777 == 0o700)
    #expect(try posixPermissions(images) & 0o777 == 0o700)
}

@Test func exporterCountsCorruptArtworkAndWritesEmptyManifest() throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("artwork", isDirectory: true)

    let corrupt = ArtworkSourceItem(
        title: "Broken",
        album: "Album",
        artist: "Artist",
        imageData: Data([0x01, 0x02, 0x03]),
        source: "music-library",
        sourceFormat: "unknown"
    )
    let stats = try ArtworkExporter.export(items: [corrupt], to: output)
    #expect(stats.itemsQueried == 1)
    #expect(stats.itemsWithArtwork == 1)
    #expect(stats.itemsExported == 0)
    #expect(stats.imagesWritten == 0)
    #expect(stats.failed == 1)

    let manifest = try JSONDecoder().decode(
        ArtworkManifest.self,
        from: Data(contentsOf: output.appendingPathComponent("manifest.json"))
    )
    #expect(manifest.entries.isEmpty)
    #expect(manifest.index == .empty)
}

@Test func manifestRejectsUnsupportedSchemaVersion() {
    let data = Data(#"{"schemaVersion":2,"source":"x","entries":[],"index":{"albumArtist":{},"titleArtist":{},"catalogId":{}}}"#.utf8)
    #expect(throws: DecodingError.self) {
        _ = try JSONDecoder().decode(ArtworkManifest.self, from: data)
    }
}

@Test func detectFormatRecognizesCommonHeaders() {
    #expect(ArtworkExporter.detectFormat(Data([0xFF, 0xD8, 0xFF, 0xE0])) == "jpeg")
    #expect(ArtworkExporter.detectFormat(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) == "png")
    #expect(ArtworkExporter.detectFormat(Data([0x47, 0x49, 0x46, 0x38])) == "gif")
    #expect(ArtworkExporter.detectFormat(Data([0x00])) == "unknown")
}
