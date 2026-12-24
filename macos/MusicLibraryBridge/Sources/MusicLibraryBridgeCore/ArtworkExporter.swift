import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO

/// Raw artwork candidate handed to the exporter by the platform adapter.
public struct ArtworkSourceItem: Equatable, Sendable {
    public let title: String
    public let album: String?
    public let artist: String?
    public let catalogIds: [String]
    public let imageData: Data
    /// Short, privacy-safe label such as "music-library" or "embedded-file".
    public let source: String
    /// Detected or reported source format label, e.g. "jpeg" or "png".
    public let sourceFormat: String

    public init(
        title: String,
        album: String? = nil,
        artist: String? = nil,
        catalogIds: [String] = [],
        imageData: Data,
        source: String,
        sourceFormat: String
    ) {
        self.title = title
        self.album = album
        self.artist = artist
        self.catalogIds = catalogIds
        self.imageData = imageData
        self.source = source
        self.sourceFormat = sourceFormat
    }
}

public struct ArtworkExportStats: Equatable, Sendable {
    public var itemsQueried = 0
    public var itemsWithArtwork = 0
    public var itemsExported = 0
    public var imagesWritten = 0
    public var keysIndexed = 0
    public var failed = 0
    public var skippedWithoutMetadata = 0
    public var existingEntriesKept = 0
    public var mergedEntries = 0
    public var mergedKeys = 0
    public var existingManifestCorrupt = false

    public init() {}
}

public struct ArtworkMergeStats: Equatable, Sendable {
    public var existingEntriesKept = 0
    public var newEntriesAdded = 0
    public var existingKeysPreserved = 0
    public var newKeysAdded = 0
    public var keyConflictsKeptExisting = 0

    public init() {}
}

public struct ArtworkThumbnail: Equatable, Sendable {
    public let data: Data
    public let width: Int
    public let height: Int
}

public enum ArtworkExportError: Error, Equatable {
    case directoryCreationFailed
    case writeFailed
}

public enum ArtworkManifestMerger {
    /// Deterministic manifest merge: existing entries and keys win on conflict,
    /// new entries fill missing IDs, and new keys only fill missing lookup keys.
    public static func merge(
        existing: ArtworkManifest?,
        incoming: ArtworkManifest
    ) -> (manifest: ArtworkManifest, stats: ArtworkMergeStats) {
        var stats = ArtworkMergeStats()
        guard let existing else {
            stats.newEntriesAdded = incoming.entries.count
            stats.newKeysAdded = incoming.index.albumArtist.count
                + incoming.index.titleArtist.count + incoming.index.catalogId.count
            return (incoming, stats)
        }

        var entriesByID: [String: ArtworkEntry] = [:]
        for entry in existing.entries where entriesByID[entry.id] == nil {
            entriesByID[entry.id] = entry
            stats.existingEntriesKept += 1
        }
        for entry in incoming.entries where entriesByID[entry.id] == nil {
            entriesByID[entry.id] = entry
            stats.newEntriesAdded += 1
        }

        func mergeIndex(
            _ old: [String: String],
            _ new: [String: String]
        ) -> [String: String] {
            var merged = old
            stats.existingKeysPreserved += old.count
            for (key, value) in new {
                if let current = merged[key] {
                    if current != value { stats.keyConflictsKeptExisting += 1 }
                } else {
                    merged[key] = value
                    stats.newKeysAdded += 1
                }
            }
            return merged
        }

        let albumArtist = mergeIndex(existing.index.albumArtist, incoming.index.albumArtist)
        let titleArtist = mergeIndex(existing.index.titleArtist, incoming.index.titleArtist)
        let catalogId = mergeIndex(existing.index.catalogId, incoming.index.catalogId)
        let merged = ArtworkManifest(
            source: existing.source.isEmpty ? incoming.source : existing.source,
            entries: entriesByID.values.sorted { $0.id < $1.id },
            index: ArtworkIndex(
                albumArtist: albumArtist,
                titleArtist: titleArtist,
                catalogId: catalogId
            )
        )
        return (merged, stats)
    }
}

public enum ArtworkExporter {
    public static let defaultMaxPixel = 512
    public static let defaultJPEGQuality = 0.82
    public static let defaultOutputRelativePath = "analysis/local/artwork"

    /// Detects a format label from magic bytes without decoding.
    public static func detectFormat(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(8))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if bytes.starts(with: [0x42, 0x4D]) { return "bmp" }
        return "unknown"
    }

    /// Downscales to fit within `maxPixel` on the longest side and encodes JPEG.
    public static func makeThumbnail(
        from data: Data,
        maxPixel: Int = defaultMaxPixel,
        quality: Double = defaultJPEGQuality
    ) -> ArtworkThumbnail? {
        guard !data.isEmpty, maxPixel > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return nil
        }
        // Flatten transparency onto white so JPEG output stays predictable.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let flattened = context.makeImage() else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            "public.jpeg" as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: max(0.1, min(1.0, quality))
        ]
        CGImageDestinationAddImage(destination, flattened, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return ArtworkThumbnail(data: output as Data, width: width, height: height)
    }

    public static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Ensures a private (`0700`) directory exists.
    public static func ensurePrivateDirectory(_ url: URL) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw ArtworkExportError.directoryCreationFailed }
            return
        }
        do {
            try fileManager.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(url.path, 0o700)
        } catch {
            throw ArtworkExportError.directoryCreationFailed
        }
    }

    /// Processes and writes items into `outputDirectory` (`0700`), with `0600`
    /// images and manifest, atomically and without any network access.
    public static func export(
        items: [ArtworkSourceItem],
        to outputDirectory: URL,
        maxPixel: Int = defaultMaxPixel,
        quality: Double = defaultJPEGQuality,
        sourceLabel: String = "local-music-library",
        mergeExistingManifest: Bool = false
    ) throws -> ArtworkExportStats {
        var stats = ArtworkExportStats()
        stats.itemsQueried = items.count

        struct Pending {
            let entry: ArtworkEntry
            let data: Data
        }
        var pendingByHash: [String: Pending] = [:]
        var albumArtistIndex: [String: String] = [:]
        var titleArtistIndex: [String: String] = [:]
        var catalogIndex: [String: String] = [:]

        for item in items {
            guard !item.imageData.isEmpty else { stats.skippedWithoutMetadata += 1; continue }
            stats.itemsWithArtwork += 1
            guard let thumbnail = makeThumbnail(from: item.imageData, maxPixel: maxPixel, quality: quality) else {
                stats.failed += 1
                continue
            }
            let hash = contentHash(thumbnail.data)
            let entry: ArtworkEntry
            if let existing = pendingByHash[hash] {
                entry = existing.entry
            } else {
                entry = ArtworkEntry(
                    id: hash,
                    file: "images/\(hash).jpg",
                    contentHash: hash,
                    source: item.source,
                    sourceFormat: item.sourceFormat.isEmpty ? detectFormat(item.imageData) : item.sourceFormat,
                    format: "jpeg",
                    byteSize: thumbnail.data.count,
                    width: thumbnail.width,
                    height: thumbnail.height
                )
                pendingByHash[hash] = Pending(entry: entry, data: thumbnail.data)
            }

            var indexedAny = false
            if let key = ArtworkKey.albumArtist(album: item.album, artist: item.artist) {
                if albumArtistIndex[key] == nil { albumArtistIndex[key] = entry.id; indexedAny = true }
                else if albumArtistIndex[key] != entry.id { albumArtistIndex[key] = entry.id }
            }
            if let key = ArtworkKey.titleArtist(title: item.title, artist: item.artist) {
                if titleArtistIndex[key] == nil { titleArtistIndex[key] = entry.id; indexedAny = true }
                else if titleArtistIndex[key] != entry.id { titleArtistIndex[key] = entry.id }
            }
            for rawID in item.catalogIds {
                if let key = ArtworkKey.catalogID(rawID) {
                    if catalogIndex[key] == nil { catalogIndex[key] = entry.id; indexedAny = true }
                    else if catalogIndex[key] != entry.id { catalogIndex[key] = entry.id }
                }
            }
            _ = indexedAny
            stats.itemsExported += 1
        }

        let imagesDirectory = outputDirectory.appendingPathComponent("images", isDirectory: true)
        try ensurePrivateDirectory(outputDirectory)
        try ensurePrivateDirectory(imagesDirectory)

        let incoming = ArtworkManifest(
            source: sourceLabel,
            entries: pendingByHash.values.map(\.entry).sorted { $0.id < $1.id },
            index: ArtworkIndex(
                albumArtist: albumArtistIndex,
                titleArtist: titleArtistIndex,
                catalogId: catalogIndex
            )
        )

        let manifestURL = outputDirectory.appendingPathComponent("manifest.json")
        var existingManifest: ArtworkManifest?
        if mergeExistingManifest, FileManager.default.fileExists(atPath: manifestURL.path) {
            do {
                let existingData = try Data(contentsOf: manifestURL)
                existingManifest = try JSONDecoder().decode(ArtworkManifest.self, from: existingData)
            } catch {
                // Keep a private backup of a corrupt/incompatible manifest, then rebuild.
                if let corruptData = try? Data(contentsOf: manifestURL) {
                    let backupURL = outputDirectory.appendingPathComponent("manifest.json.corrupt")
                    do {
                        try SnapshotWriter.writeAtomically(corruptData, to: backupURL)
                        _ = chmod(backupURL.path, 0o600)
                    } catch {
                        throw ArtworkExportError.writeFailed
                    }
                }
                stats.existingManifestCorrupt = true
                existingManifest = nil
            }
        }

        let merged: ArtworkManifest
        if mergeExistingManifest {
            let result = ArtworkManifestMerger.merge(existing: existingManifest, incoming: incoming)
            merged = result.manifest
            stats.existingEntriesKept = result.stats.existingEntriesKept
        } else {
            merged = incoming
        }

        let sortedPending = pendingByHash.values.sorted { $0.entry.id < $1.entry.id }
        do {
            for pending in sortedPending {
                let entry = pending.entry
                guard entry.file.hasPrefix("images/"), !entry.file.contains("..") else {
                    throw ArtworkExportError.writeFailed
                }
                let fileURL = outputDirectory.appendingPathComponent(entry.file)
                try SnapshotWriter.writeAtomically(pending.data, to: fileURL)
                _ = chmod(fileURL.path, 0o600)
            }
        } catch let error as ArtworkExportError {
            throw error
        } catch {
            throw ArtworkExportError.writeFailed
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifestData: Data
        do {
            manifestData = try encoder.encode(merged)
        } catch {
            throw ArtworkExportError.writeFailed
        }
        do {
            try SnapshotWriter.writeAtomically(manifestData, to: manifestURL)
            _ = chmod(manifestURL.path, 0o600)
        } catch {
            throw ArtworkExportError.writeFailed
        }

        stats.imagesWritten = sortedPending.count
        stats.keysIndexed = albumArtistIndex.count + titleArtistIndex.count + catalogIndex.count
        stats.mergedEntries = merged.entries.count
        stats.mergedKeys = merged.index.albumArtist.count
            + merged.index.titleArtist.count + merged.index.catalogId.count
        return stats
    }
}
