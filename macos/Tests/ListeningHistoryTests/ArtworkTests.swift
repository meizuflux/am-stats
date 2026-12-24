import AppKit
import CoreGraphics
import ImageIO
import XCTest
@testable import ListeningHistory

// Synthetic manifests/images only: no real library data or artwork.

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

private enum ArtworkFixture {
    static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("artwork-store-tests-\(UUID().uuidString)", isDirectory: true)
    }

    static func entry(id: String, file: String, width: Int = 32, height: Int = 32, byteSize: Int = 0) -> ArtworkEntry {
        ArtworkEntry(
            id: id,
            file: file,
            contentHash: id,
            source: "synthetic",
            sourceFormat: "png",
            format: "png",
            byteSize: byteSize,
            width: width,
            height: height
        )
    }

    static func index(album: String = "Example Album", artist: String = "Example Artist",
                      title: String = "Example Song", catalogID: String = "123456",
                      entryID: String) -> ArtworkIndex {
        ArtworkIndex(
            albumArtist: [ArtworkKeyHasher.albumArtist(album: album, artist: artist)!: entryID],
            titleArtist: [ArtworkKeyHasher.titleArtist(title: title, artist: artist)!: entryID],
            catalogId: [ArtworkKeyHasher.catalogID(catalogID)!: entryID]
        )
    }

    static func writeManifest(_ manifest: ArtworkManifest, in directory: URL) throws -> URL {
        let manifestURL = directory.appendingPathComponent("artwork/manifest.json")
        try FileManager.default.createDirectory(
            at: manifestURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: manifestURL.deletingLastPathComponent().appendingPathComponent("images"),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: manifestURL)
        return manifestURL
    }

    static func writeManifestRaw(_ data: Data, in directory: URL) throws -> URL {
        let manifestURL = directory.appendingPathComponent("artwork/manifest.json")
        try FileManager.default.createDirectory(
            at: manifestURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: manifestURL)
        return manifestURL
    }
}

final class ArtworkTests: XCTestCase {
    func testLookupHelpersUseHashedKeysAndLoadImageBesideSnapshot() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 24, height: 24, red: 0.9, green: 0.3, blue: 0.2)
        let entry = ArtworkFixture.entry(id: "abc123", file: "images/abc123.png", byteSize: png.count)
        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [entry],
            index: ArtworkFixture.index(entryID: entry.id)
        )
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file))
        let snapshotURL = dir.appendingPathComponent("dashboard.json")

        let store = try XCTUnwrap(ArtworkStore.load(beside: snapshotURL))
        XCTAssertEqual(ArtworkStore.manifestURL(beside: snapshotURL), manifestURL)
        XCTAssertEqual(store.entryCount, 1)

        // Normalization: casing and whitespace differences resolve to the same hash.
        XCTAssertEqual(store.entry(album: "  example   ALBUM ", artist: "example artist")?.id, "abc123")
        XCTAssertEqual(store.entry(title: "Example Song", artist: "Example Artist")?.id, "abc123")
        XCTAssertEqual(store.entry(catalogID: " 123456 ")?.id, "abc123")
        XCTAssertNil(store.entry(album: "Missing Album", artist: "Example Artist"))
        XCTAssertNil(store.entry(album: "  ", artist: "Example Artist"))
        XCTAssertNil(store.entry(title: "", artist: "Example Artist"))
        XCTAssertNil(store.entry(catalogID: ""))

        let image = await store.loadImage(for: entry)
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.size, NSSize(width: 24, height: 24))
        XCTAssertNotNil(store.cachedImage(for: entry))
        XCTAssertEqual(store.cachedImageCount, 1)

        let viaAlbum = await store.image(album: "Example Album", artist: "Example Artist")
        XCTAssertNotNil(viaAlbum)
        let viaTitle = await store.image(title: "Example Song", artist: "Example Artist")
        XCTAssertNotNil(viaTitle)
        let viaCatalog = await store.image(catalogID: "123456")
        XCTAssertNotNil(viaCatalog)
        let missingImage = await store.image(album: "Unknown", artist: "Example Artist")
        XCTAssertNil(missingImage)

        store.clearCache()
        XCTAssertEqual(store.cachedImageCount, 0)
    }

    func testAsyncLoadBesideSnapshotReturnsStore() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = ArtworkFixture.entry(id: "abc123", file: "images/abc123.png")
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkFixture.index(entryID: entry.id))
        _ = try ArtworkFixture.writeManifest(manifest, in: dir)
        let store = await ArtworkStore.loadAsync(beside: dir.appendingPathComponent("dashboard.json"))
        XCTAssertEqual(store?.entryCount, 1)
    }

    func testMissingInvalidAndUnsafeManifestsReturnNil() throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotURL = dir.appendingPathComponent("dashboard.json")
        XCTAssertNil(ArtworkStore.load(beside: snapshotURL))

        _ = try ArtworkFixture.writeManifestRaw(Data("not json".utf8), in: dir)
        XCTAssertNil(ArtworkStore.load(beside: snapshotURL))

        // Unsupported schemaVersion.
        let unsupported = ArtworkManifest(schemaVersion: 2, source: "synthetic", entries: [], index: ArtworkIndex())
        _ = try ArtworkFixture.writeManifest(unsupported, in: dir)
        XCTAssertNil(ArtworkStore.load(beside: snapshotURL))

        // Dangling index reference.
        let dangling = ArtworkManifest(source: "synthetic", entries: [], index: ArtworkFixture.index(entryID: "missing"))
        XCTAssertNil(ArtworkStore.load(beside: try ArtworkFixture.writeManifest(dangling, in: dir)))

        // Path traversal is rejected.
        let unsafe = ArtworkFixture.entry(id: "bad", file: "../outside.png")
        let unsafeManifest = ArtworkManifest(
            source: "synthetic",
            entries: [unsafe],
            index: ArtworkIndex()
        )
        _ = try ArtworkFixture.writeManifest(unsafeManifest, in: dir)
        XCTAssertNil(ArtworkStore.load(beside: snapshotURL))

        // Absolute file path is rejected.
        let absolute = ArtworkFixture.entry(id: "bad2", file: "/tmp/outside.png")
        let absoluteManifest = ArtworkManifest(source: "synthetic", entries: [absolute], index: ArtworkIndex())
        XCTAssertNil(ArtworkStore.load(beside: try ArtworkFixture.writeManifest(absoluteManifest, in: dir)))
    }

    func testMissingArtworkFileLoadsNilWithoutCaching() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = ArtworkFixture.entry(id: "missing", file: "images/missing.png")
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        let store = try XCTUnwrap(ArtworkStore.load(manifestURL: manifestURL))
        let image = await store.loadImage(for: entry)
        XCTAssertNil(image)
        XCTAssertEqual(store.cachedImageCount, 0)
        XCTAssertNil(store.cachedImage(for: entry))
    }

    func testInvalidImageDataLoadsNilWithoutCaching() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = ArtworkFixture.entry(id: "corrupt", file: "images/corrupt.png")
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        try Data("corrupt".utf8).write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file))
        let store = try XCTUnwrap(ArtworkStore.load(manifestURL: manifestURL))
        let image = await store.loadImage(for: entry)
        XCTAssertNil(image)
        XCTAssertEqual(store.cachedImageCount, 0)
    }

    func testBoundedCacheEvictsLeastRecentlyUsed() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 8, height: 8, red: 0.2, green: 0.6, blue: 0.4)
        let entries = (1...3).map { ArtworkFixture.entry(id: "e\($0)", file: "images/e\($0).png", byteSize: png.count) }
        let manifest = ArtworkManifest(source: "synthetic", entries: entries, index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        for entry in entries {
            try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file))
        }
        let store = try XCTUnwrap(ArtworkStore.load(manifestURL: manifestURL, cacheEntryLimit: 2))

        let firstLoad = await store.loadImage(for: entries[0])
        let secondLoad = await store.loadImage(for: entries[1])
        let firstAgain = await store.loadImage(for: entries[0])
        XCTAssertNotNil(firstLoad)
        XCTAssertNotNil(secondLoad)
        XCTAssertNotNil(firstAgain)
        XCTAssertEqual(store.cachedImageCount, 2)

        let thirdLoad = await store.loadImage(for: entries[2])
        XCTAssertNotNil(thirdLoad)
        XCTAssertEqual(store.cachedImageCount, 2)
        // entries[1] was least recently used after touching entries[0].
        XCTAssertNil(store.cachedImage(for: entries[1]))
        XCTAssertNotNil(store.cachedImage(for: entries[0]))
        XCTAssertNotNil(store.cachedImage(for: entries[2]))
    }

    func testBoundedCacheHonorsByteLimit() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 16, height: 16, red: 0.5, green: 0.1, blue: 0.7)
        let entries = (1...2).map { ArtworkFixture.entry(id: "b\($0)", file: "images/b\($0).png", width: 16, height: 16, byteSize: png.count) }
        let manifest = ArtworkManifest(source: "synthetic", entries: entries, index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        for entry in entries {
            try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file))
        }
        // Each decoded image costs width*height*4 = 1024 bytes; limit fits only one.
        let store = try XCTUnwrap(ArtworkStore.load(manifestURL: manifestURL, cacheEntryLimit: 10, cacheByteLimit: 1200))
        let loadOne = await store.loadImage(for: entries[0])
        let loadTwo = await store.loadImage(for: entries[1])
        XCTAssertNotNil(loadOne)
        XCTAssertNotNil(loadTwo)
        XCTAssertEqual(store.cachedImageCount, 1)
        XCTAssertNil(store.cachedImage(for: entries[0]))
        XCTAssertNotNil(store.cachedImage(for: entries[1]))
    }

    func testCancelledLoaderReturnsNilAndDoesNotCache() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 8, height: 8, red: 0.9, green: 0.8, blue: 0.1)
        let entry = ArtworkFixture.entry(id: "slow", file: "images/slow.png")
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        let store = try XCTUnwrap(ArtworkStore.load(
            manifestURL: manifestURL,
            dataLoader: { _ in
                Thread.sleep(forTimeInterval: 0.15)
                return png
            }
        ))

        let task = Task { await store.loadImage(for: entry) }
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(store.cachedImageCount, 0)

        // A task cancelled before starting also returns nil promptly.
        let preCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await store.loadImage(for: entry)
        }
        let preResult = await preCancelled.value
        XCTAssertNil(preResult)
        XCTAssertEqual(store.cachedImageCount, 0)
    }

    func testConcurrentLoadsAreThreadSafe() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 20, height: 20, red: 0.1, green: 0.7, blue: 0.3)
        let entry = ArtworkFixture.entry(id: "shared", file: "images/shared.png", byteSize: png.count)
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file))
        let store = try XCTUnwrap(ArtworkStore.load(manifestURL: manifestURL))

        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    await store.loadImage(for: entry) != nil
                }
            }
            var outcomes: [Bool] = []
            for await value in group { outcomes.append(value) }
            return outcomes
        }
        XCTAssertEqual(results.count, 16)
        XCTAssertTrue(results.allSatisfy { $0 })
        XCTAssertEqual(store.cachedImageCount, 1)
    }

    @MainActor
    func testPlaceholderMonogramAccessibilityAndDrawSizes() throws {
        _ = NSApplication.shared
        let view = AlbumArtView(cornerStyle: .rounded(radius: 10))
        XCTAssertEqual(view.intrinsicContentSize, NSSize(width: 44, height: 44))
        XCTAssertEqual(view.accessibilityLabel(), "Album artwork placeholder")
        XCTAssertEqual(view.accessibilityRole(), .image)
        XCTAssertTrue(view.isAccessibilityElement())

        view.monogram = "  a!b9 "
        XCTAssertEqual(view.monogram, "AB")
        XCTAssertEqual(view.accessibilityLabel(), "Album artwork placeholder AB")
        XCTAssertEqual(view.monogram, "AB")

        view.accessibilityText = "Synthetic album cover"
        XCTAssertEqual(view.accessibilityLabel(), "Synthetic album cover")
        XCTAssertEqual(view.accessibilityHelp(), "No local artwork available")

        let image = NSImage(size: NSSize(width: 40, height: 20))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 40, height: 20)).fill()
        image.unlockFocus()
        view.artwork = image
        XCTAssertEqual(view.accessibilityHelp(), "Album artwork")
        XCTAssertEqual(view.accessibilityLabel(), "Synthetic album cover")

        // Assigning the same image instance should not thrash display.
        view.needsDisplay = false
        view.artwork = image
        XCTAssertFalse(view.needsDisplay)

        view.monogram = "xy"
        XCTAssertEqual(view.monogram, "XY")
        view.cornerStyle = .circular
        view.cornerStyle = .square
        view.cornerStyle = .rounded(radius: 12)

        // Drawing should succeed at compact, wide, and empty sizes.
        for size in [NSSize(width: 64, height: 64), NSSize(width: 160, height: 90), NSSize(width: 0, height: 0)] {
            view.frame = NSRect(origin: .zero, size: size)
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            if let rep, size.width > 0, size.height > 0 {
                view.cacheDisplay(in: view.bounds, to: rep)
                XCTAssertGreaterThan(rep.pixelsWide, 0)
                XCTAssertGreaterThan(rep.pixelsHigh, 0)
            }
        }

        // Placeholder path also draws without artwork.
        view.artwork = nil
        view.frame = NSRect(x: 0, y: 0, width: 80, height: 80)
        let placeholderRep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: placeholderRep)
        XCTAssertGreaterThan(placeholderRep.pixelsWide, 0)
        XCTAssertEqual(view.accessibilityLabel(), "Synthetic album cover")
    }

    @MainActor
    func testPlaceholderAccessibilityUpdatesWhenExplicitTextCleared() {
        _ = NSApplication.shared
        let view = AlbumArtView()
        view.monogram = "q"
        view.accessibilityText = "Explicit"
        XCTAssertEqual(view.accessibilityLabel(), "Explicit")
        view.accessibilityText = nil
        XCTAssertEqual(view.accessibilityLabel(), "Album artwork placeholder Q")
        view.cornerStyle = .rounded(radius: 0)
        view.cornerStyle = .rounded(radius: 0)
        XCTAssertEqual(view.cornerStyle, .rounded(radius: 0))
    }
}
