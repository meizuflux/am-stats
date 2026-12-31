import AppKit
import CoreGraphics
import Dispatch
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
        let appCache = AppArtworkCache(directoryURL: dir.appendingPathComponent("app-cache", isDirectory: true))
        try appCache.ensureDirectories()
        let snapshotURL = dir.appendingPathComponent("snapshots/\(UUID().uuidString)/listening.duckdb")
        let artworkRoot = ArtworkStore.artworkRootURL(beside: snapshotURL)
        let imagesDir = artworkRoot.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try makePNG(width: 32, height: 32, red: 1, green: 0, blue: 0)
            .write(to: artworkRoot.appendingPathComponent(entry.file))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: ArtworkStore.manifestURL(beside: snapshotURL))
        let library = try XCTUnwrap(CoverLibrary(sourcePath: snapshotURL.path, artworkCache: appCache))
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

    func testLargeArtworkDecodesCappedAt512AndCacheCostReflectsDecodedPixels() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 1200, height: 900, red: 0.25, green: 0.5, blue: 0.75)
        let first = ArtworkFixture.entry(id: "large1", file: "images/large1.png", width: 1200, height: 900, byteSize: png.count)
        let second = ArtworkFixture.entry(id: "large2", file: "images/large2.png", width: 1200, height: 900, byteSize: png.count)
        let manifest = ArtworkManifest(source: "synthetic", entries: [first, second], index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(first.file))
        try png.write(to: manifestURL.deletingLastPathComponent().appendingPathComponent(second.file))

        // Capped decoded cost is 512*384*4 (solid PNG data.count is far smaller).
        let cappedCost = max(512 * 384 * 4, png.count)
        let store = try XCTUnwrap(ArtworkStore.load(
            manifestURL: manifestURL,
            cacheEntryLimit: 10,
            cacheByteLimit: cappedCost * 2
        ))
        let image = await store.loadImage(for: first)
        let rep = try XCTUnwrap(image?.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(rep.pixelsWide, 512)
        XCTAssertEqual(rep.pixelsHigh, 384)
        XCTAssertLessThanOrEqual(max(rep.pixelsWide, rep.pixelsHigh), 512)
        XCTAssertEqual(image?.size, NSSize(width: 512, height: 384))
        if let image {
            XCTAssertEqual(ArtworkImageDecoder.cost(for: image, byteCount: png.count), cappedCost)
            XCTAssertEqual(ArtworkImageDecoder.cost(pixelsWide: 512, pixelsHigh: 384, byteCount: 0), 512 * 384 * 4)
        }

        let secondImage = await store.loadImage(for: second)
        XCTAssertNotNil(secondImage)
        // Two capped images fit exactly in 2*cappedCost; two full-res entries would not both fit.
        XCTAssertEqual(store.cachedImageCount, 2)
        XCTAssertNotNil(store.cachedImage(for: first))
        XCTAssertNotNil(store.cachedImage(for: second))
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

        // Shared cost helper retains overflow safety for direct huge pixel
        // counts and clamps negatives, but manifest dims no longer drive cost:
        // store loads below cost from decoded (capped) pixels, so the huge
        // manifest entry yields a small capped cost with no Int.max surprise.
        XCTAssertEqual(ArtworkImageDecoder.cost(pixelsWide: Int.max, pixelsHigh: Int.max, byteCount: Int.max), Int.max)
        XCTAssertEqual(ArtworkImageDecoder.cost(pixelsWide: -16, pixelsHigh: -16, byteCount: -1_024), 0)
        XCTAssertEqual(ArtworkImageDecoder.cost(pixelsWide: 512, pixelsHigh: 512, byteCount: 0), 512 * 512 * 4)

        let store = try XCTUnwrap(ArtworkStore.load(
            manifestURL: manifestURL,
            cacheEntryLimit: 10,
            cacheByteLimit: 4_096
        ))
        let hugeImage = await store.loadImage(for: huge)
        XCTAssertNotNil(hugeImage)
        XCTAssertEqual(store.cachedImageCount, 1)
        if let hugeImage {
            // Decoded 12x12 cost, not manifest Int.max dims.
            XCTAssertEqual(ArtworkImageDecoder.cost(for: hugeImage, byteCount: png.count), max(12 * 12 * 4, png.count))
        }
        let negativeImage = await store.loadImage(for: negative)
        XCTAssertNotNil(negativeImage)
        // Both small decoded images fit together; old Int.max manifest cost
        // (clamped to the byte limit) would have evicted the first entry.
        XCTAssertEqual(store.cachedImageCount, 2)
        XCTAssertNotNil(store.cachedImage(for: huge))
        XCTAssertNotNil(store.cachedImage(for: negative))
    }

    func testCancelledLoaderReturnsNilAndDoesNotCache() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = makePNG(width: 8, height: 8, red: 0.9, green: 0.8, blue: 0.1)
        let entry = ArtworkFixture.entry(id: "slow", file: "images/slow.png")
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkIndex())
        let manifestURL = try ArtworkFixture.writeManifest(manifest, in: dir)
        let loaderStarted = DispatchSemaphore(value: 0)
        let allowLoaderReturn = DispatchSemaphore(value: 0)
        let store = try XCTUnwrap(ArtworkStore.load(
            manifestURL: manifestURL,
            dataLoader: { _ in
                loaderStarted.signal()
                _ = allowLoaderReturn.wait(timeout: .now() + 5)
                return png
            }
        ))

        let task = Task { await store.loadImage(for: entry) }
        XCTAssertTrue(loaderStarted.wait(timeout: .now() + 5) == .success)
        task.cancel()
        allowLoaderReturn.signal()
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
                await Task.yield()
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
    func testNewRemoteCoversWriteToAppWideCache() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotURL = dir.appendingPathComponent("dashboard.json")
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

        let stats = await ArtworkCacheInspector(cache: appCache).stats()
        XCTAssertEqual(stats.remoteCount, 1)
        XCTAssertEqual(stats.remoteBytes, Int64(png.count))
    }

    @MainActor
    func testRemoteArtworkFallsBackToNextCatalogIDAfterLookupMiss() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        func song(_ id: String, _ title: String, _ artist: String, plays: Int) -> SongRecord {
            SongRecord(
                id: id,
                title: title,
                artist: artist,
                months: [SongMonth(month: "2024-03", plays: plays, skips: 0, milliseconds: Int64(plays) * 1_000)],
                catalogID: id
            )
        }
        let songs = [
            song("100001", "Stale Top", "Fallback Artist", plays: 100),
            song("100002", "Next Song", "Fallback Artist", plays: 10),
            song("200001", "Exact Stale", "Other Artist", plays: 100),
            song("200002", "Other Good", "Other Artist", plays: 10)
        ]
        try DuckDBTestFixture.writeDashboardDatabase(
            to: dbURL,
            endDate: "2024-03-15",
            rows: [],
            songs: (through: "2024-03-15", records: songs)
        )

        let appCache = AppArtworkCache(directoryURL: dir.appendingPathComponent("app-cache", isDirectory: true))
        try appCache.ensureDirectories()
        let png = makePNG(width: 16, height: 16, red: 0.3, green: 0.7, blue: 0.4)
        let miss = Data("{\"results\":[]}".utf8)
        let hit = mockLookupJSON()
        let transport = MockArtworkTransport { url in
            if url.host == "itunes.apple.com" {
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "id" })?.value
                return (id == "100001" || id == "200001") ? (miss, 200, nil) : (hit, 200, nil)
            }
            return (png, 200, nil)
        }
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: appCache.remoteDirectoryURL,
            transport: transport,
            minInterval: 0,
            sleeper: { _ in }
        )
        let library = try XCTUnwrap(CoverLibrary(
            sourcePath: dbURL.path,
            remoteFetcher: fetcher,
            isRemoteFetchEnabled: { true },
            requireVisibleWindow: false,
            scrollDebounce: 0,
            artworkCache: appCache
        ))
        let artistImage = await library.fetchRemoteImage(
            id: nil,
            title: nil,
            artist: "Fallback Artist"
        )
        XCTAssertNotNil(artistImage)

        let songImage = await library.fetchRemoteImage(
            id: "200001",
            title: "Exact Stale",
            artist: "Other Artist"
        )
        XCTAssertNil(songImage, "Song rows must not borrow another song's cover from the same artist")

        let lookupIDs = transport.requestedURLs.compactMap { url -> String? in
            guard url.host == "itunes.apple.com" else { return nil }
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value
        }
        XCTAssertEqual(lookupIDs, ["100001", "100002", "200001"])
    }

    @MainActor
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

        let overridden = ArtworkPrefetchPlanner.plan(songs: songs, playlists: playlists, landingYear: 2023)
        XCTAssertEqual(overridden.landingYear, 2023)
        XCTAssertEqual(overridden.tier1CatalogIDs.first, "400001")
    }

    @MainActor
    func testActivityOnlyArtworkPrefersAlbumArtistAndBlocksTitleOnlyLocalAndRemoteFallback() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent(ListeningDatabaseLocation.fileName)

        // Confirmed song in v_artwork_catalog_ids shares title "Ambiguous Hit" with a missing-artist
        // activity_only row, proving the title-only fallback would attach "Wrong Artist" cover art.
        try DuckDBTestFixture.writeV2Database(
            to: dbURL,
            activityRows: [
                V2ActivityRow(
                    date: "2024-04-01",
                    artist: "Wrong Artist",
                    title: "Ambiguous Hit",
                    album: "Wrong Album",
                    milliseconds: 120_000,
                    trackID: 1
                ),
                V2ActivityRow(
                    date: "2024-04-02",
                    artist: nil,
                    title: "Ambiguous Hit",
                    album: "Other Album",
                    milliseconds: 90_000,
                    matchReason: "activity_only",
                    trackID: 2,
                    trackRecordingReason: "activity_only"
                ),
                V2ActivityRow(
                    date: "2024-04-02",
                    artist: "Artist A",
                    title: "Shared Song",
                    album: "Real Album",
                    milliseconds: 150_000,
                    matchReason: "activity_only",
                    trackID: 3,
                    trackRecordingReason: "activity_only"
                )
            ]
        )
        // Add a confirmed catalog ID for track 1 (Wrong Artist) so v_artwork_catalog_ids resolves title-only.
        try DuckDBTestFixture.executeSQL("""
            INSERT INTO track_identifiers (row_id, namespace, external_id, track_id, match_status, reason)
            SELECT source_row, 'apple_music', '999111', 1, 'confirmed', 'fixture'
            FROM tracks WHERE track_id = 1;
            """, on: dbURL)
        let artworkRoot = ArtworkStore.artworkRootURL(beside: dbURL)
        let imagesDir = artworkRoot.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        let redPNG = makePNG(width: 16, height: 16, red: 1, green: 0, blue: 0)
        let greenPNG = makePNG(width: 16, height: 16, red: 0, green: 1, blue: 0)
        let bluePNG = makePNG(width: 16, height: 16, red: 0, green: 0, blue: 1)
        try redPNG.write(to: imagesDir.appendingPathComponent("album.png"))
        try greenPNG.write(to: imagesDir.appendingPathComponent("title.png"))
        try bluePNG.write(to: imagesDir.appendingPathComponent("wrong.png"))

        let albumEntry = ArtworkFixture.entry(id: "album", file: "images/album.png", byteSize: redPNG.count)
        let titleEntry = ArtworkFixture.entry(id: "title", file: "images/title.png", byteSize: greenPNG.count)
        let wrongEntry = ArtworkFixture.entry(id: "wrong", file: "images/wrong.png", byteSize: bluePNG.count)
        let manifest = ArtworkManifest(
            source: "synthetic",
            entries: [albumEntry, titleEntry, wrongEntry],
            index: ArtworkIndex(
                albumArtist: [
                    try XCTUnwrap(ArtworkKeyHasher.albumArtist(album: "Real Album", artist: "Artist A")): "album"
                ],
                titleArtist: [
                    try XCTUnwrap(ArtworkKeyHasher.titleArtist(title: "Shared Song", artist: "Artist A")): "title",
                    try XCTUnwrap(ArtworkKeyHasher.titleArtist(title: "Ambiguous Hit", artist: "Wrong Artist")): "wrong"
                ]
            )
        )
        try JSONEncoder().encode(manifest).write(to: ArtworkStore.manifestURL(beside: dbURL))

        let appCache = AppArtworkCache(directoryURL: dir.appendingPathComponent("app-cache", isDirectory: true))
        try appCache.ensureDirectories()
        // Pre-seed remote disk cache for 999111 AND track network calls.
        let remoteHash = try XCTUnwrap(ArtworkKeyHasher.catalogID("999111"))
        try bluePNG.write(to: appCache.remoteDirectoryURL.appendingPathComponent("\(remoteHash).img"))
        let transport = MockArtworkTransport { _ in
            (bluePNG, 200, nil)
        }
        let fetcher = AppleArtworkFetcher(
            cacheDirectory: appCache.remoteDirectoryURL,
            transport: transport,
            minInterval: 0,
            sleeper: { _ in }
        )
        let library = try XCTUnwrap(CoverLibrary(
            sourcePath: dbURL.path,
            remoteFetcher: fetcher,
            isRemoteFetchEnabled: { true },
            requireVisibleWindow: false,
            scrollDebounce: 0,
            artworkCache: appCache
        ))

        func isRedDominant(_ image: NSImage?) -> Bool {
            guard let tiff = image?.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let color = rep.colorAt(x: 8, y: 8)?.usingColorSpace(.deviceRGB) else { return false }
            return color.redComponent > 0.8 && color.blueComponent < 0.2 && color.redComponent > color.greenComponent * 2
        }

        // 1. activity_only song WITH artist + album prefers albumArtist (red) over titleArtist (green).
        let recoveredActivityOnly = SongRecord(
            id: "track:3",
            title: "Shared Song",
            artist: "Artist A",
            months: [SongMonth(month: "2024-04", plays: 0, skips: 0, milliseconds: 150_000)],
            albumTitle: "Real Album",
            recordingReason: "activity_only"
        )
        let cell = SongListCellView(frame: NSRect(x: 0, y: 0, width: 420, height: 52))
        cell.configure(song: recoveredActivityOnly, covers: library)
        await cell.cover.request?.value
        XCTAssertTrue(isRedDominant(cell.cover.artwork), "SongListCellView should prefer albumArtist cover for activity_only with album+artist")

        let detail = SongDetailView(frame: NSRect(x: 0, y: 0, width: 480, height: 420))
        detail.covers = library
        detail.update(song: recoveredActivityOnly)
        await detail.cover.request?.value
        XCTAssertTrue(isRedDominant(detail.cover.artwork), "SongDetailView should prefer albumArtist cover for activity_only with album+artist")

        let detailPage = SongDetailPageView(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
        let pageForRecovered = MusicSongPage(
            title: recoveredActivityOnly.title,
            artist: recoveredActivityOnly.displayArtist,
            artistRoute: nil,
            record: recoveredActivityOnly,
            route: .song(recordingID: nil, trackID: 3, id: recoveredActivityOnly.id, title: recoveredActivityOnly.title, artist: recoveredActivityOnly.displayArtist),
            songsStatus: .available,
            daysStatus: .missing,
            observed: nil,
            notes: []
        )
        detailPage.render(page: pageForRecovered, activeScope: .allTime, canGoBack: false, covers: library, coverageText: "", coverageHelp: nil)
        await detailPage.cover.request?.value
        XCTAssertTrue(isRedDominant(detailPage.cover.artwork), "SongDetailPageView should prefer albumArtist cover for activity_only with album+artist")

        // 2. Missing-artist activity_only row MUST NOT receive wrong local or remote cover via title alone.
        let missingArtistActivityOnly = SongRecord(
            id: "track:2",
            title: "Ambiguous Hit",
            artist: nil,
            months: [SongMonth(month: "2024-04", plays: 0, skips: 0, milliseconds: 90_000)],
            albumTitle: "Other Album",
            recordingReason: "activity_only"
        )
        cell.configure(song: missingArtistActivityOnly, covers: library)
        await cell.cover.request?.value
        XCTAssertNil(cell.cover.artwork, "SongListCellView must not assign title-only cover to missing-artist activity_only row")

        detail.update(song: missingArtistActivityOnly)
        await detail.cover.request?.value
        XCTAssertNil(detail.cover.artwork, "SongDetailView must not assign title-only cover to missing-artist activity_only row")

        let pageForMissing = MusicSongPage(
            title: missingArtistActivityOnly.title,
            artist: nil,
            artistRoute: nil,
            record: missingArtistActivityOnly,
            route: .song(recordingID: nil, trackID: 2, id: missingArtistActivityOnly.id, title: missingArtistActivityOnly.title, artist: nil),
            songsStatus: .available,
            daysStatus: .missing,
            observed: nil,
            notes: []
        )
        detailPage.render(page: pageForMissing, activeScope: .allTime, canGoBack: false, covers: library, coverageText: "", coverageHelp: nil)
        await detailPage.cover.request?.value
        XCTAssertNil(detailPage.cover.artwork, "SongDetailPageView must not assign title-only cover to missing-artist activity_only row")
        XCTAssertTrue(transport.requestedURLs.isEmpty, "Missing-artist activity_only row must not trigger remote artwork lookup")

        // 3. Day-only SongDetailPageView: single album+artist resolves albumArtist; missing artist blocks title-only.
        let singleAlbumObserved = MusicObservedSong(
            observedMilliseconds: 150_000,
            observedDayCount: 1,
            firstObservationDate: "2024-04-02",
            lastObservationDate: "2024-04-02",
            observationDates: ["2024-04-02"],
            dailyTime: ["2024-04-02": 150_000],
            plays: MusicCounterCoverage(value: nil, matchedRows: 0, totalRows: 1),
            skips: MusicCounterCoverage(value: nil, matchedRows: 0, totalRows: 1),
            albums: [
                MusicAlbumLink(
                    title: "Real Album",
                    artist: "Artist A",
                    observedMilliseconds: 150_000,
                    observedDayCount: 1,
                    trackCount: 1,
                    route: .album(id: nil, title: "Real Album", artist: "Artist A", artistIsKnown: true)
                )
            ],
            rowsWithMissingAlbum: 0,
            missingAlbumMilliseconds: 0
        )
        let dayOnlyWithAlbum = MusicSongPage(
            title: "Shared Song",
            artist: "Artist A",
            artistRoute: nil,
            record: nil,
            route: .song(recordingID: nil, trackID: nil, id: nil, title: "Shared Song", artist: "Artist A"),
            songsStatus: .available,
            daysStatus: .available,
            observed: singleAlbumObserved,
            notes: []
        )
        detailPage.render(page: dayOnlyWithAlbum, activeScope: .allTime, canGoBack: false, covers: library, coverageText: "", coverageHelp: nil)
        await detailPage.dayOnlyCover.request?.value
        XCTAssertTrue(isRedDominant(detailPage.dayOnlyCover.artwork), "Day-only SongDetailPageView should pass single observed album and prefer albumArtist")

        let dayOnlyMissingArtist = MusicSongPage(
            title: "Ambiguous Hit",
            artist: nil,
            artistRoute: nil,
            record: nil,
            route: .song(recordingID: nil, trackID: nil, id: nil, title: "Ambiguous Hit", artist: nil),
            songsStatus: .available,
            daysStatus: .available,
            observed: nil,
            notes: []
        )
        detailPage.render(page: dayOnlyMissingArtist, activeScope: .allTime, canGoBack: false, covers: library, coverageText: "", coverageHelp: nil)
        await detailPage.dayOnlyCover.request?.value
        XCTAssertNil(detailPage.dayOnlyCover.artwork, "Day-only SongDetailPageView without artist must not attach title-only cover")

        // 4. Preserve existing default behavior for known/non-activity_only lookup.
        let preserved = await library.localImage(id: nil, title: "Ambiguous Hit", artist: nil, album: nil)
        XCTAssertNotNil(preserved, "Default CoverLibrary title-only lookup should stay preserved for existing callers")

        // 5. Even when local manifest has no matching entry, allowTitleOnlyFallback: false blocks
        // remote disk cache AND live network lookup via title-only catalog ID resolution.
        let emptyManifestDir = dir.appendingPathComponent("remote-only", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyManifestDir, withIntermediateDirectories: true)
        let emptyDB = emptyManifestDir.appendingPathComponent(ListeningDatabaseLocation.fileName)
        try FileManager.default.copyItem(at: dbURL, to: emptyDB)
        let emptyLibrary = try XCTUnwrap(CoverLibrary(
            sourcePath: emptyDB.path,
            remoteFetcher: fetcher,
            isRemoteFetchEnabled: { true },
            requireVisibleWindow: false,
            scrollDebounce: 0,
            artworkCache: appCache
        ))
        let blockedCachedRemote = await emptyLibrary.image(
            id: "track:2",
            title: "Ambiguous Hit",
            artist: nil,
            album: "Other Album",
            allowTitleOnlyFallback: false
        )
        XCTAssertNil(blockedCachedRemote, "allowTitleOnlyFallback: false must block cached remote cover lookup")
        let blockedLiveRemote = await emptyLibrary.fetchRemoteImage(
            id: "track:2",
            title: "Ambiguous Hit",
            artist: nil,
            allowTitleOnlyFallback: false
        )
        XCTAssertNil(blockedLiveRemote, "allowTitleOnlyFallback: false must block live remote fetch")
        XCTAssertTrue(transport.requestedURLs.isEmpty)
    }

    @MainActor
    func testAlbumArtViewMemoryHitIsSynchronousAndGenerationSafe() async throws {
        let dir = ArtworkFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = ArtworkFixture.entry(id: "cover", file: "images/cover.png")
        let manifest = ArtworkManifest(source: "synthetic", entries: [entry], index: ArtworkFixture.index(entryID: entry.id))
        let appCache = AppArtworkCache(directoryURL: dir.appendingPathComponent("app-cache", isDirectory: true))
        try appCache.ensureDirectories()
        let snapshotURL = dir.appendingPathComponent("snapshots/\(UUID().uuidString)/listening.duckdb")
        let artworkRoot = ArtworkStore.artworkRootURL(beside: snapshotURL)
        let imagesDir = artworkRoot.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try makePNG(width: 32, height: 32, red: 1, green: 0, blue: 0)
            .write(to: artworkRoot.appendingPathComponent(entry.file))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: ArtworkStore.manifestURL(beside: snapshotURL))
        let library = try XCTUnwrap(CoverLibrary(sourcePath: snapshotURL.path, artworkCache: appCache))

        let view = AlbumArtView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        view.display(using: library, id: "123456", title: "Different Name")
        await view.request?.value
        let first = try XCTUnwrap(view.artwork)

        // Cell reuse for the same song: memory hit must land synchronously,
        // with no intervening nil placeholder frame and no async task.
        view.display(using: library, id: "123456", title: "Different Name")
        XCTAssertTrue(view.artwork === first)
        XCTAssertNil(view.request)

        // A stale async miss started before a newer sync hit must not win.
        view.display(using: library, id: "other", title: "Missing Cover")
        let stale = view.request
        XCTAssertNil(view.artwork)
        view.display(using: library, id: "123456", title: "Different Name")
        XCTAssertTrue(view.artwork === first)
        await stale?.value
        XCTAssertTrue(view.artwork === first)
    }

    func testPlaylistArtworkStoreNegativeCacheSuppressesReprobeUntilCleared() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("playlist-negative-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PlaylistArtworkStore(directoryURL: dir)
        let firstMiss = await store.image(title: "Later Mix")
        XCTAssertNil(firstMiss)

        // The file appears after the miss (e.g. extraction finished later);
        // the negative cache suppresses reprobing until explicitly cleared.
        let key = try XCTUnwrap(ArtworkKeyHasher.playlist(title: "Later Mix"))
        try makePNG(width: 16, height: 16, red: 0.2, green: 0.8, blue: 0.2)
            .write(to: dir.appendingPathComponent("\(key).png"))
        let suppressed = await store.image(title: "Later Mix")
        XCTAssertNil(suppressed)
        store.clearCache()
        let afterClear = await store.image(title: "Later Mix")
        XCTAssertNotNil(afterClear)
    }

    func testPlaylistArtworkStoreNegativeCacheIsBounded() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("playlist-negative-bound-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PlaylistArtworkStore(directoryURL: dir, cacheEntryLimit: 2)
        for title in ["Bound A", "Bound B", "Bound C"] {
            let miss = await store.image(title: title)
            XCTAssertNil(miss)
        }
        // Oldest miss was evicted at the entry limit, so it reprobes and finds
        // the file that appeared in the meantime.
        let key = try XCTUnwrap(ArtworkKeyHasher.playlist(title: "Bound A"))
        try makePNG(width: 16, height: 16, red: 0.2, green: 0.2, blue: 0.8)
            .write(to: dir.appendingPathComponent("\(key).png"))
        let reprobed = await store.image(title: "Bound A")
        XCTAssertNotNil(reprobed)
    }

}
