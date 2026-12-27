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
    @MainActor
    func testSongCoverFromManagedSnapshotAndReusedRow() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = ArtworkFixture.entry(id: "cover", file: "images/cover.png")
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkFixture.index(entryID: entry.id))
        let file = try ArtworkFixture.writeManifest(manifest, in: dir)
        try makePNG(width: 32, height: 32, red: 1, green: 0, blue: 0)
            .write(to: file.deletingLastPathComponent().appendingPathComponent(entry.file))
        let path = dir.appendingPathComponent("snapshots/\(UUID().uuidString)/dashboard.json").path
        let library = try XCTUnwrap(CoverLibrary(sourcePath: path))
        let row = SongListCellView()
        let first = SongRecord(id: "123456", title: "Different Name", artist: nil, months: [])
        let second = SongRecord(id: "other", title: "Missing Cover", artist: nil, months: [])
        row.configure(song: first, covers: library)
        await row.cover.request?.value
        XCTAssertNotNil(row.cover.artwork)
        row.configure(song: first, covers: library)
        let pending = row.cover.request
        row.configure(song: second, covers: library)
        XCTAssertNil(row.cover.artwork)
        await pending?.value
        await row.cover.request?.value
        XCTAssertNil(row.cover.artwork)
        XCTAssertEqual(row.cover.monogram, "MC")
        let byName = await library.image(id: nil, title: "Example Song", artist: "Example Artist", album: nil)
        XCTAssertNotNil(byName)
        let byAlbum = await library.image(id: nil, title: nil, artist: "Example Artist", album: "Example Album")
        XCTAssertNotNil(byAlbum)
    }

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

    func testOversizedAndNegativeManifestDimensionsClampCacheCostWithoutCrashing() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 12, height: 12, red: 0.4, green: 0.2, blue: 0.8)
        let huge = ArtworkFixture.entry(
            id: "huge",
            file: "images/huge.png",
            width: Int.max,
            height: Int.max,
            byteSize: Int.max
        )
        let negative = ArtworkFixture.entry(
            id: "negative",
            file: "images/negative.png",
            width: -16,
            height: -16,
            byteSize: -1_024
        )
        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [huge, negative],
            index: ArtworkIndex()
        )
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(huge.file))
        try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(negative.file))

        XCTAssertEqual(ArtworkStore.pixelCost(for: huge), Int.max)
        XCTAssertEqual(ArtworkStore.pixelCost(for: negative), 0)

        let store = try XCTUnwrap(ArtworkStore.load(
            manifestURL: manifestURL,
            cacheEntryLimit: 1,
            cacheByteLimit: 4_096
        ))
        let hugeImage = await store.loadImage(for: huge)
        XCTAssertNotNil(hugeImage)
        XCTAssertEqual(store.cachedImageCount, 1)
        let negativeImage = await store.loadImage(for: negative)
        XCTAssertNotNil(negativeImage)
        XCTAssertEqual(store.cachedImageCount, 1)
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

    // MARK: - AppleArtworkFetcher & on-demand CoverLibrary tests (synthetic mocks only)

    private final class MockArtworkTransport: ArtworkHTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requestedURLs: [URL] = []
        var handler: @Sendable (URL) async throws -> (Data, Int, TimeInterval?)

        init(handler: @escaping @Sendable (URL) async throws -> (Data, Int, TimeInterval?)) {
            self.handler = handler
        }

        func fetch(url: URL) async throws -> (data: Data, statusCode: Int, retryAfterSeconds: TimeInterval?) {
            let currentHandler = lock.withLock {
                requestedURLs.append(url)
                return handler
            }
            let result = try await currentHandler(url)
            return (result.0, result.1, result.2)
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return requestedURLs.count
        }
    }

    private final class LockedClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_700_000_000)
        func now() -> Date {
            lock.lock()
            defer { lock.unlock() }
            current = current.addingTimeInterval(1)
            return current
        }
    }

    private final class SleepRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var intervals: [TimeInterval] = []
        func record(_ interval: TimeInterval) {
            lock.lock()
            intervals.append(interval)
            lock.unlock()
        }
        var current: [TimeInterval] {
            lock.lock()
            defer { lock.unlock() }
            return intervals
        }
    }

    private func mockLookupJSON(artworkURL: String = "https://is1-ssl.mzstatic.com/image/thumb/Music/100x100bb.jpg") -> Data {
        try! JSONSerialization.data(withJSONObject: ["results": [["artworkUrl100": artworkURL]]])
    }

    func testStrictCatalogIDLookupAndCDNValidation() {
        XCTAssertEqual(AppleArtworkFetcher.validatedCatalogID("123456"), "123456")
        XCTAssertEqual(AppleArtworkFetcher.validatedCatalogID(" 9876543210 "), "9876543210")
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID(nil))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID(""))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID("0"))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID("000"))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID("-123"))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID("+123"))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID("123,456"))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID("abc123"))
        XCTAssertNil(AppleArtworkFetcher.validatedCatalogID(String(repeating: "1", count: 21)))

        let lookup = AppleArtworkFetcher.lookupURL(for: "123456")
        XCTAssertEqual(lookup?.absoluteString, "https://itunes.apple.com/lookup?id=123456&country=us")
        XCTAssertNil(AppleArtworkFetcher.lookupURL(for: "123,456"))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "http://itunes.apple.com/lookup?id=123&country=us")!))
        XCTAssertTrue(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://itunes.apple.com/lookup?id=123,456&country=us")!))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://itunes.apple.com/lookup?id=123,123&country=us")!))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://itunes.apple.com/lookup?id=123,&country=us")!))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://itunes.apple.com/lookup?id=123,abc&country=us")!))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://itunes.apple.com/lookup?id=123&term=secret")!))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://evil.example/lookup?id=123&country=us")!))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://user@itunes.apple.com/lookup?id=123&country=us")!))
        XCTAssertFalse(AppleArtworkFetcher.isAllowedLookupURL(URL(string: "https://itunes.apple.com:8443/lookup?id=123&country=us")!))

        XCTAssertNotNil(AppleArtworkFetcher.validateArtworkURL("https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"))
        XCTAssertNil(AppleArtworkFetcher.validateArtworkURL("http://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"))
        XCTAssertNil(AppleArtworkFetcher.validateArtworkURL("https://evilmzstatic.com/image.jpg"))
        XCTAssertNil(AppleArtworkFetcher.validateArtworkURL("https://mzstatic.com/image.jpg"))
        XCTAssertNil(AppleArtworkFetcher.validateArtworkURL("https://example.com/image.jpg"))
        XCTAssertNil(AppleArtworkFetcher.validateArtworkURL("https://user@is1-ssl.mzstatic.com/image.jpg"))

        let upgraded = AppleArtworkFetcher.selectArtworkURL(from: mockLookupJSON())
        XCTAssertEqual(upgraded?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/600x600bb.jpg")
        let untrusted = AppleArtworkFetcher.selectArtworkURL(from: mockLookupJSON(artworkURL: "https://evil.example/100x100bb.jpg"))
        XCTAssertNil(untrusted)
    }

    func testFetcherCachesHashedFilesDeduplicatesRateLimitsAndBacksOff() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("artwork/remote", isDirectory: true)
        let png = makePNG(width: 24, height: 24, red: 0.2, green: 0.4, blue: 0.9)
        let lookupData = mockLookupJSON()
        let sleepRecorder = SleepRecorder()

        let transport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" {
                try await Task.sleep(nanoseconds: 25_000_000)
                return (lookupData, 200, nil)
            }
            return (png, 200, nil)
        }
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: cacheDir,
            transport: transport,
            minInterval: 1.0,
            sleeper: { sleepRecorder.record($0) }
        )

        // Concurrent requests for the same ID coalesce to 1 lookup + 1 CDN image request.
        async let a = fetcher.image(forCatalogID: "424242", allowNetwork: true)
        async let b = fetcher.image(forCatalogID: "424242", allowNetwork: true)
        let (imgA, imgB) = await (a, b)
        XCTAssertNotNil(imgA)
        XCTAssertNotNil(imgB)
        XCTAssertEqual(transport.count, 2)
        XCTAssertEqual(transport.requestedURLs.first?.absoluteString, "https://itunes.apple.com/lookup?id=424242&country=us")
        XCTAssertEqual(transport.requestedURLs.last?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/600x600bb.jpg")

        // Disk cache uses SHA-256 hash filename (no raw catalog ID) and 0600 permissions.
        let files = try FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
        let imgFile = try XCTUnwrap(files.first { $0.pathExtension == "img" })
        XCTAssertFalse(imgFile.lastPathComponent.contains("424242"))
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: imgFile.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)

        // New fetcher instance serves from disk with zero network calls even when allowNetwork == false.
        let offlineTransport = MockArtworkTransport { _ in XCTFail("Must not hit network on disk cache hit"); return (Data(), 500, nil) }
        let reloaded = AppleArtworkFetcher(cacheDirectory: cacheDir, transport: offlineTransport, minInterval: 0)
        let fromDisk = await reloaded.image(forCatalogID: "424242", allowNetwork: false)
        XCTAssertNotNil(fromDisk)
        XCTAssertEqual(offlineTransport.count, 0)

        // Second distinct ID hits rate-limiter interval (~1.0s requested sleep).
        let second = await fetcher.image(forCatalogID: "515151", allowNetwork: true)
        XCTAssertNotNil(second)
        XCTAssertGreaterThan(sleepRecorder.current.last ?? 0, 0.5)

        // HTTP 429 records backoff + negative miss cache so subsequent call skips network.
        let rateLimitedTransport = MockArtworkTransport { _ in (Data(), 429, 12) }
        let limitedFetcher = AppleArtworkFetcher(
            cacheDirectory: dir.appendingPathComponent("limited", isDirectory: true),
            transport: rateLimitedTransport,
            minInterval: 0,
            sleeper: { _ in }
        )
        let miss1 = await limitedFetcher.image(forCatalogID: "999999", allowNetwork: true)
        XCTAssertNil(miss1)
        XCTAssertEqual(rateLimitedTransport.count, 1)
        let miss2 = await limitedFetcher.image(forCatalogID: "999999", allowNetwork: true)
        XCTAssertNil(miss2)
        XCTAssertEqual(rateLimitedTransport.count, 1)

        // Invalid/non-image response body is rejected and never saved.
        let corruptTransport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" { return (lookupData, 200, nil) }
            return (Data("not an image".utf8), 200, nil)
        }
        let corruptDir = dir.appendingPathComponent("corrupt", isDirectory: true)
        let corruptFetcher = AppleArtworkFetcher(cacheDirectory: corruptDir, transport: corruptTransport, minInterval: 0)
        let corruptImg = await corruptFetcher.image(forCatalogID: "777777", allowNetwork: true)
        XCTAssertNil(corruptImg)
        let corruptFiles = (try? FileManager.default.contentsOfDirectory(at: corruptDir, includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(corruptFiles.contains { $0.pathExtension == "img" })
    }

    func testArtworkFetchPolicyDisabledUnderTestsAndImportAndHeadless() {
        XCTAssertTrue(ArtworkFetchPolicy.isRunningUnderTests)
        XCTAssertTrue(ArtworkFetchPolicy.isProcessDisabled)
        ArtworkFetchPolicy.setImportInProgress(true)
        XCTAssertTrue(ArtworkFetchPolicy.isProcessDisabled)
        ArtworkFetchPolicy.setImportInProgress(false)
        ArtworkFetchPolicy.setProcessDisabled(true)
        XCTAssertTrue(ArtworkFetchPolicy.isProcessDisabled)
        ArtworkFetchPolicy.setProcessDisabled(false)
    }

    @MainActor
    func testCoverLibraryLocalPriorityVisibilityDebounceAndDisabledGating() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let localPNG = makePNG(width: 16, height: 16, red: 1, green: 0, blue: 0)
        let remotePNG = makePNG(width: 16, height: 16, red: 0, green: 1, blue: 0)
        let localEntry = ArtworkFixture.entry(id: "local1", file: "images/local1.png")
        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [localEntry],
            index: ArtworkFixture.index(album: "Local Album", artist: "Local Artist", title: "Local Song", catalogID: "111111", entryID: localEntry.id)
        )
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        try localPNG.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(localEntry.file))
        let snapshotPath = dir.appendingPathComponent("dashboard.json").path

        let lookupData = mockLookupJSON()
        let transport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" { return (lookupData, 200, nil) }
            return (remotePNG, 200, nil)
        }
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: dir.appendingPathComponent("artwork/remote", isDirectory: true),
            transport: transport,
            minInterval: 0,
            sleeper: { _ in }
        )

        var enabled = true
        let library = try XCTUnwrap(CoverLibrary(
            sourcePath: snapshotPath,
            remoteFetcher: fetcher,
            isRemoteFetchEnabled: { enabled },
            requireVisibleWindow: false,
            scrollDebounce: 0.02,
            catalogIDResolver: { title, artist in
                if title == "Resolved Song" && artist == "Resolved Artist" { return "222222" }
                return nil
            }
        ))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = container

        // 1) Local hit takes priority with zero network calls.
        let localArt = AlbumArtView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        container.addSubview(localArt)
        localArt.display(using: library, id: "111111", title: "Local Song", artist: "Local Artist")
        await localArt.request?.value
        XCTAssertNotNil(localArt.artwork)
        XCTAssertEqual(transport.count, 0)

        // 2) Hidden ancestor prevents network fetch.
        let hiddenParent = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 60))
        hiddenParent.isHidden = true
        let hiddenChild = AlbumArtView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        hiddenParent.addSubview(hiddenChild)
        container.addSubview(hiddenParent)
        hiddenChild.display(using: library, id: "333333", title: "Hidden Song", artist: "Hidden Artist")
        await hiddenChild.request?.value
        XCTAssertNil(hiddenChild.artwork)
        XCTAssertEqual(transport.count, 0)

        // 3) Clipped outside scroll view prevents network fetch until scrolled into view.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 400))
        let scrolledTile = AlbumArtView(frame: NSRect(x: 10, y: 300, width: 44, height: 44))
        doc.addSubview(scrolledTile)
        scroll.documentView = doc
        container.addSubview(scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        scrolledTile.display(using: library, id: "444444", title: "Scrolled Song", artist: "Scrolled Artist")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(transport.count, 0)

        // Scrolling into view triggers on-demand debounced fetch.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 280))
        scroll.reflectScrolledClipView(scroll.contentView)
        let deadline = Date().addingTimeInterval(1.0)
        while scrolledTile.artwork == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(scrolledTile.artwork)
        XCTAssertEqual(transport.count, 2)

        // 4) Disabled setting makes zero network calls.
        enabled = false
        let disabledTile = AlbumArtView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        container.addSubview(disabledTile)
        disabledTile.display(using: library, id: "555555", title: "Disabled Song", artist: "Disabled Artist")
        await disabledTile.request?.value
        XCTAssertNil(disabledTile.artwork)
        XCTAssertEqual(transport.count, 2)

        // 5) Re-enabling + catalog index fallback fetches on demand for later viewed song.
        enabled = true
        let resolvedTile = AlbumArtView(frame: NSRect(x: 50, y: 0, width: 44, height: 44))
        container.addSubview(resolvedTile)
        resolvedTile.display(using: library, id: nil, title: "Resolved Song", artist: "Resolved Artist")
        await resolvedTile.request?.value
        XCTAssertNotNil(resolvedTile.artwork)
        XCTAssertEqual(transport.count, 4)
        XCTAssertTrue(transport.requestedURLs.contains { $0.absoluteString == "https://itunes.apple.com/lookup?id=222222&country=us" })
    }

    @MainActor
    func testReenablingArtworkFetchRetriesAlreadyDisplayedTile() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let remotePNG = makePNG(width: 16, height: 16, red: 0, green: 1, blue: 0)
        let lookupData = mockLookupJSON()
        let transport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" { return (lookupData, 200, nil) }
            return (remotePNG, 200, nil)
        }
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: dir.appendingPathComponent("artwork/remote", isDirectory: true),
            transport: transport,
            minInterval: 0,
            sleeper: { _ in }
        )

        var enabled = false
        let library = try XCTUnwrap(CoverLibrary(
            sourcePath: dir.appendingPathComponent("dashboard.json").path,
            remoteFetcher: fetcher,
            isRemoteFetchEnabled: { enabled },
            requireVisibleWindow: false,
            scrollDebounce: 0.02
        ))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = container

        let tile = AlbumArtView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        container.addSubview(tile)
        tile.display(using: library, id: "555555", title: "Disabled Song", artist: "Disabled Artist")
        await tile.request?.value
        XCTAssertNil(tile.artwork)
        XCTAssertNil(tile.request)
        XCTAssertEqual(transport.count, 0)

        enabled = true
        NotificationCenter.default.post(name: .appSettingsDidChange, object: nil)
        let deadline = Date().addingTimeInterval(1.0)
        while tile.artwork == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(tile.artwork)
        XCTAssertEqual(transport.count, 2)
    }

    @MainActor
    func testWelcomeViewExposesDefaultOnArtworkToggleWithDisclosure() {
        _ = NSApplication.shared
        let welcome = WelcomeView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        XCTAssertEqual(welcome.fetchArtworkCheckbox.title, ArtworkPrivacyCopy.toggleTitle)
        XCTAssertEqual(welcome.fetchArtworkCheckbox.state, .on)
        XCTAssertTrue(welcome.fetchArtworkDisclosure.stringValue.contains("itunes.apple.com"))
        XCTAssertTrue(welcome.fetchArtworkDisclosure.stringValue.contains("mzstatic.com"))
        var welcomeValues: [Bool] = []
        welcome.onToggleFetchArtwork = { welcomeValues.append($0) }
        welcome.fetchArtworkCheckbox.performClick(nil)
        XCTAssertEqual(welcomeValues, [false])
    }

    // MARK: - App-wide artwork cache, batch lookup & tiered prefetch tests

    private func lookupJSON(for ids: [String], artworkURL: String = "https://is1-ssl.mzstatic.com/image/thumb/Music/100x100bb.jpg") -> Data {
        let results: [[String: Any]] = ids.map { ["trackId": NSNumber(value: Int($0) ?? 0), "artworkUrl100": artworkURL] }
        return try! JSONSerialization.data(withJSONObject: ["results": results])
    }

    private func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    func testBatchLookupURLValidationDeduplicationAndChunking() throws {
        let url = AppleArtworkFetcher.lookupURL(forCatalogIDs: [" 123 ", "456", "123", "abc", "0", "456"])
        XCTAssertEqual(url?.absoluteString, "https://itunes.apple.com/lookup?id=123,456&country=us")
        XCTAssertNil(AppleArtworkFetcher.lookupURL(forCatalogIDs: []))
        XCTAssertNil(AppleArtworkFetcher.lookupURL(forCatalogIDs: ["abc", "0"]))
        XCTAssertEqual(AppleArtworkFetcher.normalizedBatchCatalogIDs(["123", " 123 ", "456", "bad", "0"]), ["123", "456"])

        let tooMany = (1...41).map(String.init)
        XCTAssertNil(AppleArtworkFetcher.lookupURL(forCatalogIDs: tooMany))
        let chunked = AppleArtworkFetcher.lookupURLs(forCatalogIDs: tooMany)
        XCTAssertEqual(chunked.count, 2)
        let firstIDs = URLComponents(url: chunked[0], resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "id" })?.value?.split(separator: ",")
        let secondIDs = URLComponents(url: chunked[1], resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "id" })?.value?.split(separator: ",")
        XCTAssertEqual(firstIDs?.count, AppleArtworkFetcher.maxBatchLookupIDs)
        XCTAssertEqual(secondIDs?.count, 1)
        XCTAssertTrue(chunked.allSatisfy(AppleArtworkFetcher.isAllowedLookupURL))
    }

    func testBatchLookupParsingDeduplicationAndUntrustedResults() {
        let urlA = "https://is1-ssl.mzstatic.com/image/thumb/Music/A/100x100bb.jpg"
        let urlB = "https://is2-ssl.mzstatic.com/image/thumb/Music/B/100x100bb.jpg"
        let json = try! JSONSerialization.data(withJSONObject: ["results": [
            ["trackId": NSNumber(value: 111), "artworkUrl100": urlA],
            ["collectionId": "222", "artistId": NSNumber(value: 333), "artworkUrl100": urlB],
            ["trackId": "not-a-number", "artworkUrl100": urlA],
            ["trackId": NSNumber(value: 444), "artworkUrl100": "https://evil.example/100x100bb.jpg"],
            ["trackId": NSNumber(value: 111), "artworkUrl100": urlB]
        ]])
        let mapping = AppleArtworkFetcher.selectArtworkURLs(from: json)
        XCTAssertEqual(mapping["111"]?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/A/600x600bb.jpg")
        XCTAssertEqual(mapping["222"]?.absoluteString, "https://is2-ssl.mzstatic.com/image/thumb/Music/B/600x600bb.jpg")
        XCTAssertEqual(mapping["333"]?.absoluteString, "https://is2-ssl.mzstatic.com/image/thumb/Music/B/600x600bb.jpg")
        XCTAssertNil(mapping["444"])
        XCTAssertNil(mapping["not-a-number"])
        XCTAssertEqual(mapping.count, 3)
        XCTAssertTrue(AppleArtworkFetcher.selectArtworkURLs(from: Data("{}".utf8)).isEmpty)
    }

    func testBatchFetcherSingleLookupDownloadsDeduplicatesAndCachesOnDisk() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("cache/remote", isDirectory: true)
        let png = makePNG(width: 24, height: 24, red: 0.2, green: 0.6, blue: 0.3)
        let lookupData = lookupJSON(for: ["100001", "100002"])
        let transport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" { return (lookupData, 200, nil) }
            return (png, 200, nil)
        }
        let fetcher = AppleArtworkFetcher(cacheDirectory: cacheDir, transport: transport, minInterval: 0, sleeper: { _ in })

        let images = await fetcher.images(
            forCatalogIDs: ["100001", "100002", "100001", "bad", "100003"],
            allowNetwork: true
        )
        XCTAssertEqual(Set(images.keys), Set(["100001", "100002"]))
        XCTAssertEqual(transport.count, 3, "One batched lookup plus one CDN image per resolved ID")
        XCTAssertEqual(transport.requestedURLs.first?.absoluteString, "https://itunes.apple.com/lookup?id=100001,100002,100003&country=us")
        XCTAssertTrue(transport.requestedURLs.dropFirst().allSatisfy { $0.host?.hasSuffix(".mzstatic.com") == true })

        let files = try FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.filter { $0.pathExtension == "img" }.count, 2)
        for id in ["100001", "100002"] {
            let hash = try XCTUnwrap(ArtworkKeyHasher.catalogID(id))
            XCTAssertTrue(files.contains { $0.lastPathComponent == "\(hash).img" })
            XCTAssertFalse(files.contains { $0.lastPathComponent.contains(id) })
        }

        let offlineTransport = MockArtworkTransport { _ in XCTFail("Must not hit network on disk cache hit"); return (Data(), 500, nil) }
        let reloaded = AppleArtworkFetcher(cacheDirectory: cacheDir, transport: offlineTransport, minInterval: 0)
        let fromDisk = await reloaded.images(forCatalogIDs: ["100002", "100001"], allowNetwork: false)
        XCTAssertEqual(Set(fromDisk.keys), Set(["100001", "100002"]))
        XCTAssertEqual(offlineTransport.count, 0)
    }

    func testBatchFetcherHandles429PartialResultsAndMissCache() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 16, height: 16, red: 0.8, green: 0.1, blue: 0.1)

        let limitedTransport = MockArtworkTransport { _ in (Data(), 429, 30) }
        let limited = AppleArtworkFetcher(
            cacheDirectory: dir.appendingPathComponent("limited", isDirectory: true),
            transport: limitedTransport,
            minInterval: 0,
            sleeper: { _ in }
        )
        let first = await limited.images(forCatalogIDs: ["200001", "200002"], allowNetwork: true)
        XCTAssertTrue(first.isEmpty)
        XCTAssertEqual(limitedTransport.count, 1)
        let second = await limited.images(forCatalogIDs: ["200001", "200002"], allowNetwork: true)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(limitedTransport.count, 1, "429 records negative misses so a retry does not hammer Apple")

        let partialLookup = lookupJSON(for: ["200001"])
        let partialTransport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" { return (partialLookup, 200, nil) }
            return (png, 200, nil)
        }
        let partial = AppleArtworkFetcher(
            cacheDirectory: dir.appendingPathComponent("partial", isDirectory: true),
            transport: partialTransport,
            minInterval: 0,
            sleeper: { _ in }
        )
        let partialResult = await partial.images(forCatalogIDs: ["200001", "200002"], allowNetwork: true)
        XCTAssertEqual(Set(partialResult.keys), Set(["200001"]))
        XCTAssertEqual(partialTransport.count, 2, "One lookup plus one CDN download for the resolved ID only")
    }

    func testAppArtworkCacheResolutionAndInspectorStatsPreviewAndClearing() async throws {
        let overridePath = "/tmp/artwork-cache-override-\(UUID().uuidString)"
        let overrideURL = AppArtworkCache.resolveDefaultDirectoryURL(
            environment: [AppArtworkCache.environmentOverrideKey: overridePath]
        )
        XCTAssertEqual(overrideURL.path, URL(fileURLWithPath: overridePath).standardizedFileURL.path)

        let testURL = AppArtworkCache.resolveDefaultDirectoryURL(
            environment: ["XCTestConfigurationFilePath": "1"]
        )
        XCTAssertTrue(
            testURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path),
            "Tests must never resolve to the real user caches directory"
        )
        XCTAssertFalse(testURL.path.contains("/Library/Caches/ListeningHistory/artwork"))

        let root = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AppArtworkCache(directoryURL: root)
        try cache.ensureDirectories()
        XCTAssertEqual(cache.localDirectoryURL, root.appendingPathComponent("local", isDirectory: true))
        XCTAssertEqual(cache.remoteDirectoryURL, root.appendingPathComponent("remote", isDirectory: true))
        XCTAssertEqual(cache.playlistsDirectoryURL, root.appendingPathComponent("playlists", isDirectory: true))

        let localPNG = makePNG(width: 20, height: 10, red: 1, green: 0, blue: 0)
        let remotePNG = makePNG(width: 24, height: 24, red: 0, green: 1, blue: 0)
        let playlistPNG = makePNG(width: 12, height: 12, red: 0, green: 0, blue: 1)

        let localEntry = ArtworkFixture.entry(id: "local", file: "images/local.png", width: 20, height: 10, byteSize: localPNG.count)
        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [localEntry],
            index: ArtworkFixture.index(entryID: localEntry.id)
        )
        let localFile = cache.localDirectoryURL.appendingPathComponent(localEntry.file)
        try FileManager.default.createDirectory(at: localFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try localPNG.write(to: localFile)
        try JSONEncoder().encode(manifest).write(to: cache.localManifestURL)

        let remoteFile = cache.remoteDirectoryURL.appendingPathComponent("\(ArtworkKeyHasher.catalogID("123456")!).img")
        try remotePNG.write(to: remoteFile)
        let playlistFile = cache.playlistsDirectoryURL.appendingPathComponent("\(ArtworkKeyHasher.playlist(title: "Example Mix")!).png")
        try playlistPNG.write(to: playlistFile)

        let inspector = ArtworkCacheInspector(cache: cache)
        let stats = await inspector.stats()
        XCTAssertEqual(stats.localCount, 1)
        XCTAssertEqual(stats.remoteCount, 1)
        XCTAssertEqual(stats.playlistsCount, 1)
        XCTAssertEqual(stats.totalCount, 3)
        XCTAssertEqual(stats.localBytes, Int64(localPNG.count))
        XCTAssertEqual(stats.remoteBytes, Int64(remotePNG.count))
        XCTAssertEqual(stats.playlistsBytes, Int64(playlistPNG.count))
        XCTAssertEqual(stats.totalBytes, Int64(localPNG.count + remotePNG.count + playlistPNG.count))
        XCTAssertEqual(stats.bytes(for: .remote), Int64(remotePNG.count))
        XCTAssertEqual(stats.count(for: .playlists), 1)
        XCTAssertFalse(stats.isEmpty)

        let entries = await inspector.cachedEntries(limit: 10)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(Set(entries.map(\.bucket)), Set(ArtworkCacheBucket.allCases))
        let localItem = try XCTUnwrap(entries.first { $0.bucket == .local })
        XCTAssertEqual(localItem.pixelWidth, 20)
        XCTAssertEqual(localItem.pixelHeight, 10)
        XCTAssertEqual(localItem.pixelDescription, "20×10")
        XCTAssertEqual(localItem.byteSize, Int64(localPNG.count))
        let remoteItem = try XCTUnwrap(entries.first { $0.bucket == .remote })
        XCTAssertEqual(remoteItem.pixelWidth, 24)
        XCTAssertEqual(remoteItem.pixelHeight, 24)
        let limitedEntries = await inspector.cachedEntries(limit: 1)
        XCTAssertEqual(limitedEntries.count, 1)
        let zeroEntries = await inspector.cachedEntries(limit: 0)
        XCTAssertTrue(zeroEntries.isEmpty)

        try await inspector.clearRemoteCache()
        let afterRemote = await inspector.stats()
        XCTAssertEqual(afterRemote.remoteCount, 0)
        XCTAssertEqual(afterRemote.localCount, 1)
        XCTAssertEqual(afterRemote.playlistsCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: remoteFile.path))

        try await inspector.clearAllCache()
        let afterAll = await inspector.stats()
        XCTAssertTrue(afterAll.isEmpty)
        XCTAssertEqual(afterAll.totalBytes, 0)
        let clearedEntries = await inspector.cachedEntries(limit: 10)
        XCTAssertTrue(clearedEntries.isEmpty)
    }

    @MainActor
    func testLegacyFallbackReadsBesideSnapshotAndRemoteCache() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotURL = dir.appendingPathComponent("dashboard.json")
        let legacyRoot = ArtworkStore.artworkRootURL(beside: snapshotURL)

        let legacyPNG = makePNG(width: 18, height: 18, red: 0.9, green: 0.4, blue: 0.1)
        let entry = ArtworkFixture.entry(id: "legacy1", file: "images/legacy1.png", width: 18, height: 18, byteSize: legacyPNG.count)
        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [entry],
            index: ArtworkFixture.index(album: "Legacy Album", artist: "Legacy Artist", title: "Legacy Song", catalogID: "123456", entryID: entry.id)
        )
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        try legacyPNG.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file))

        let legacyRemoteDir = legacyRoot.appendingPathComponent("remote", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyRemoteDir, withIntermediateDirectories: true)
        let legacyRemoteHash = try XCTUnwrap(ArtworkKeyHasher.catalogID("123456"))
        try legacyPNG.write(to: legacyRemoteDir.appendingPathComponent("\(legacyRemoteHash).img"))

        let appCache = AppArtworkCache(directoryURL: dir.appendingPathComponent("app-cache", isDirectory: true))
        try appCache.ensureDirectories()
        let offlineTransport = MockArtworkTransport { _ in XCTFail("Legacy reads must not hit network"); return (Data(), 500, nil) }
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: appCache.remoteDirectoryURL,
            fallbackCacheDirectories: [legacyRemoteDir],
            transport: offlineTransport,
            minInterval: 0
        )
        let library = try XCTUnwrap(CoverLibrary(
            sourcePath: snapshotURL.path,
            remoteFetcher: fetcher,
            isRemoteFetchEnabled: { false },
            requireVisibleWindow: false,
            artworkCache: appCache
        ))

        let legacyImage = await library.localImage(
            id: "123456",
            title: "Legacy Song",
            artist: "Legacy Artist",
            album: "Legacy Album"
        )
        XCTAssertNotNil(legacyImage)
        let legacyRemote = await fetcher.images(forCatalogIDs: ["123456"], allowNetwork: false)
        XCTAssertNotNil(legacyRemote["123456"])
        XCTAssertEqual(offlineTransport.count, 0)
    }

    @MainActor
    func testNewRemoteCoversWriteToAppWideCacheNotLegacySnapshotDirectory() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotURL = dir.appendingPathComponent("dashboard.json")
        let legacyRemoteDir = ArtworkStore.artworkRootURL(beside: snapshotURL).appendingPathComponent("remote", isDirectory: true)
        let appCache = AppArtworkCache(directoryURL: dir.appendingPathComponent("app-cache", isDirectory: true))
        try appCache.ensureDirectories()

        let png = makePNG(width: 16, height: 16, red: 0.2, green: 0.2, blue: 0.8)
        let lookupData = lookupJSON(for: ["333333"])
        let transport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" { return (lookupData, 200, nil) }
            return (png, 200, nil)
        }
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: appCache.remoteDirectoryURL,
            fallbackCacheDirectories: [legacyRemoteDir],
            transport: transport,
            minInterval: 0,
            sleeper: { _ in }
        )
        let library = try XCTUnwrap(CoverLibrary(
            sourcePath: snapshotURL.path,
            remoteFetcher: fetcher,
            isRemoteFetchEnabled: { true },
            requireVisibleWindow: false,
            artworkCache: appCache
        ))

        let image = await library.fetchRemoteImage(catalogID: "333333")
        XCTAssertNotNil(image)
        let appFiles = try FileManager.default.contentsOfDirectory(at: appCache.remoteDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertEqual(appFiles.filter { $0.pathExtension == "img" }.count, 1)
        let legacyFiles = (try? FileManager.default.contentsOfDirectory(at: legacyRemoteDir, includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(legacyFiles.isEmpty)

        let stats = await ArtworkCacheInspector(cache: appCache).stats()
        XCTAssertEqual(stats.remoteCount, 1)
        XCTAssertEqual(stats.remoteBytes, Int64(png.count))
    }

    func testRemoteDiskCacheEvictsLeastRecentlyUsedAtByteLimit() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("remote", isDirectory: true)
        let png = makePNG(width: 16, height: 16, red: 0.4, green: 0.4, blue: 0.4)
        let lookupData = mockLookupJSON()
        let transport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" { return (lookupData, 200, nil) }
            return (png, 200, nil)
        }
        let clock = LockedClock()
        let byteLimit = png.count * 2
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: cacheDir,
            transport: transport,
            minInterval: 0,
            maxDiskBytesProvider: { byteLimit },
            clock: { clock.now() },
            sleeper: { _ in }
        )

        for id in ["100001", "100002", "100003"] {
            let image = await fetcher.image(forCatalogID: id, allowNetwork: true)
            XCTAssertNotNil(image)
        }

        let files = try FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey])
        let imgFiles = files.filter { $0.pathExtension == "img" }
        XCTAssertEqual(imgFiles.count, 2)
        XCTAssertLessThanOrEqual(imgFiles.reduce(Int64(0)) { $0 + fileSize($1) }, Int64(byteLimit))
        let oldestHash = try XCTUnwrap(ArtworkKeyHasher.catalogID("100001"))
        XCTAssertFalse(files.contains { $0.lastPathComponent == "\(oldestHash).img" }, "Oldest entry should be evicted first")
        for id in ["100002", "100003"] {
            let hash = try XCTUnwrap(ArtworkKeyHasher.catalogID(id))
            XCTAssertTrue(files.contains { $0.lastPathComponent == "\(hash).img" })
        }
    }

    func testPrefetchPlannerPrioritizesLandingYearThenAllTimeAndCapsTier2() {
        func month(_ key: String, plays: Int) -> SongMonth {
            SongMonth(month: key, plays: plays, skips: 0, milliseconds: Int64(plays) * 1_000)
        }
        var songs: [SongRecord] = []
        for index in 1...6 {
            let plays = 11 - index
            songs.append(SongRecord(
                id: "30000\(index)",
                title: "Y\(index)",
                artist: "Artist \(index)",
                months: [month("2024-01", plays: plays)]
            ))
        }
        songs.append(SongRecord(
            id: "400001",
            title: "Old Favorite",
            artist: "Old Artist",
            months: [month("2023-01", plays: 100)]
        ))
        for index in 1...70 {
            songs.append(SongRecord(
                id: String(format: "600%03d", index),
                title: String(format: "F%03d", index),
                artist: nil,
                months: [month("2022-01", plays: 1)]
            ))
        }
        let playlists = [
            ArtworkPrefetchPlaylist(title: "Mix One", representativeCatalogID: "300001", listenedMs: 100),
            ArtworkPrefetchPlaylist(title: "Mix Two", representativeCatalogID: "500001", listenedMs: 50),
            ArtworkPrefetchPlaylist(title: "   ", representativeCatalogID: "500002", listenedMs: 999)
        ]

        let plan = ArtworkPrefetchPlanner.plan(songs: songs, playlists: playlists)
        XCTAssertEqual(plan.landingYear, 2024)
        XCTAssertEqual(plan.tier1PlaylistTitles, ["Mix One", "Mix Two"])
        XCTAssertEqual(
            plan.tier1CatalogIDs,
            ["300001", "300002", "300003", "300004", "300005", "400001", "500001"]
        )
        XCTAssertEqual(plan.tier1CatalogIDs.count, Set(plan.tier1CatalogIDs).count)
        XCTAssertEqual(plan.tier2CatalogIDs.count, ArtworkPrefetchPlanner.tier2Limit)
        XCTAssertEqual(plan.tier2CatalogIDs.count, Set(plan.tier2CatalogIDs).count)
        XCTAssertTrue(Set(plan.tier2CatalogIDs).isDisjoint(with: Set(plan.tier1CatalogIDs)))
        XCTAssertEqual(plan.tier2CatalogIDs.first, "300006")
        XCTAssertTrue(plan.tier2CatalogIDs.allSatisfy { AppleArtworkFetcher.validatedCatalogID($0) == $0 })

        // Explicit landing year override moves that year's songs to the front.
        let overridden = ArtworkPrefetchPlanner.plan(songs: songs, playlists: playlists, landingYear: 2023)
        XCTAssertEqual(overridden.landingYear, 2023)
        XCTAssertEqual(overridden.tier1CatalogIDs.first, "400001")
    }

}
