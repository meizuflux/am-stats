import AVFoundation
import Darwin
import Foundation

/// Embedded artwork and lookup metadata extracted from one local media file.
public struct LocalMediaArtwork: Equatable, Sendable {
    public let title: String
    public let album: String?
    public let artist: String?
    public let catalogIds: [String]
    public let imageData: Data
    public let sourceFormat: String

    public init(
        title: String,
        album: String? = nil,
        artist: String? = nil,
        catalogIds: [String] = [],
        imageData: Data,
        sourceFormat: String = ""
    ) {
        self.title = title
        self.album = album
        self.artist = artist
        self.catalogIds = catalogIds
        self.imageData = imageData
        self.sourceFormat = sourceFormat
    }
}

public struct LocalMediaScanStats: Equatable, Sendable {
    public var directoriesVisited = 0
    public var filesScanned = 0
    public var unsupportedFiles = 0
    public var symlinksSkipped = 0
    public var skippedZeroByte = 0
    public var skippedTooLarge = 0
    public var skippedNoArtwork = 0
    public var unreadableFiles = 0
    public var permissionErrors = 0
    public var withArtwork = 0

    public init() {}
}

public struct LocalMediaScanResult: Equatable, Sendable {
    public let items: [ArtworkSourceItem]
    public let stats: LocalMediaScanStats

    public init(items: [ArtworkSourceItem], stats: LocalMediaScanStats) {
        self.items = items
        self.stats = stats
    }
}

/// Recursive, symlink-safe scanner for embedded artwork in local audio files.
/// All metadata is passed through only as hashed lookup keys by the exporter;
/// neither this scanner nor the CLI prints file names or raw metadata.
public enum LocalMediaScanner {
    public static let supportedExtensions: Set<String> = [
        "m4a", "mp3", "flac", "aiff", "aif", "wav", "alac", "m4b", "mp4", "aac"
    ]
    public static let defaultMaxFileSize = 128 * 1024 * 1024

    public typealias ArtworkExtractor = @Sendable (URL) throws -> LocalMediaArtwork?

    private struct FileInfo {
        let mode: mode_t
        let inode: ino_t
        let device: dev_t
        let size: off_t

        var isSymlink: Bool { (mode & S_IFMT) == S_IFLNK }
        var isDirectory: Bool { (mode & S_IFMT) == S_IFDIR }
        var isRegular: Bool { (mode & S_IFMT) == S_IFREG }
    }

    private static func lstatInfo(_ path: String) -> FileInfo? {
        var info = stat()
        let result = path.withCString { lstat($0, &info) }
        guard result == 0 else { return nil }
        return FileInfo(
            mode: info.st_mode,
            inode: info.st_ino,
            device: info.st_dev,
            size: info.st_size
        )
    }

    public static func scan(
        directory: URL,
        maxFileSize: Int = defaultMaxFileSize,
        extractor: @escaping ArtworkExtractor = AVFoundationMediaExtractor.extract
    ) -> LocalMediaScanResult {
        var stats = LocalMediaScanStats()
        var items: [ArtworkSourceItem] = []
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: directory.path) else {
            return LocalMediaScanResult(items: [], stats: stats)
        }

        var visitedDirectories = Set<String>()
        var stack: [URL] = [directory]

        while let current = stack.popLast() {
            let currentPath = current.path
            if let info = lstatInfo(currentPath), info.isDirectory {
                let key = "\(info.device):\(info.inode)"
                if !visitedDirectories.insert(key).inserted { continue }
            }
            let entries: [URL]
            do {
                entries = try fileManager.contentsOfDirectory(
                    at: current,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            } catch {
                stats.permissionErrors += 1
                continue
            }
            stats.directoriesVisited += 1

            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard let info = lstatInfo(entry.path) else {
                    stats.unreadableFiles += 1
                    continue
                }
                if info.isSymlink {
                    stats.symlinksSkipped += 1
                    continue
                }
                if info.isDirectory {
                    stack.append(entry)
                    continue
                }
                guard info.isRegular else { continue }

                let ext = entry.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else {
                    stats.unsupportedFiles += 1
                    continue
                }
                stats.filesScanned += 1
                if info.size <= 0 {
                    stats.skippedZeroByte += 1
                    continue
                }
                if info.size > Int64(maxFileSize) {
                    stats.skippedTooLarge += 1
                    continue
                }

                let extracted: LocalMediaArtwork?
                do {
                    extracted = try extractor(entry)
                } catch {
                    stats.unreadableFiles += 1
                    continue
                }
                guard let extracted, !extracted.imageData.isEmpty else {
                    stats.skippedNoArtwork += 1
                    continue
                }
                stats.withArtwork += 1
                let format = extracted.sourceFormat.isEmpty
                    ? ArtworkExporter.detectFormat(extracted.imageData)
                    : extracted.sourceFormat
                items.append(ArtworkSourceItem(
                    title: extracted.title,
                    album: extracted.album,
                    artist: extracted.artist,
                    catalogIds: extracted.catalogIds,
                    imageData: extracted.imageData,
                    source: "embedded-media-file",
                    sourceFormat: format
                ))
            }
        }

        return LocalMediaScanResult(items: items, stats: stats)
    }
}

/// AVFoundation-backed metadata/artwork extraction from a local media file.
public enum AVFoundationMediaExtractor {
    private final class ResultBox: @unchecked Sendable {
        var result: Result<LocalMediaArtwork?, Error>?
    }

    public static func extract(from url: URL) throws -> LocalMediaArtwork? {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()
        Task {
            do {
                let common = try await asset.load(.commonMetadata)
                let all = try await asset.load(.metadata)
                var title: String?
                var artist: String?
                var album: String?
                var artworkData: Data?
                var catalogIds: [String] = []

                func considerArtwork(_ item: AVMetadataItem) async {
                    guard artworkData == nil else { return }
                    let identifier = item.identifier?.rawValue.lowercased() ?? ""
                    let isArtwork = item.commonKey?.rawValue == "artwork"
                        || identifier.contains("artwork")
                        || identifier.contains("coverart")
                    guard isArtwork else { return }
                    if let data = try? await item.load(.dataValue), !data.isEmpty {
                        artworkData = data
                    }
                }

                for item in common {
                    await considerArtwork(item)
                    switch item.commonKey {
                    case .commonKeyTitle:
                        if title == nil, let value = try? await item.load(.stringValue) {
                            title = value
                        }
                    case .commonKeyArtist:
                        if artist == nil, let value = try? await item.load(.stringValue) {
                            artist = value
                        }
                    case .commonKeyAlbumName:
                        if album == nil, let value = try? await item.load(.stringValue) {
                            album = value
                        }
                    default:
                        break
                    }
                }
                for item in all {
                    await considerArtwork(item)
                    let identifier = item.identifier?.rawValue.lowercased() ?? ""
                    let isCatalog = identifier.contains("contentid")
                        || identifier.contains("catalogid")
                        || identifier.contains("cnid")
                        || identifier.contains("atid")
                    if isCatalog, let value = try? await item.load(.stringValue) {
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty, !catalogIds.contains(trimmed) {
                            catalogIds.append(trimmed)
                        }
                    }
                }

                guard let artworkData, !artworkData.isEmpty else {
                    box.result = .success(nil)
                    semaphore.signal()
                    return
                }
                box.result = .success(LocalMediaArtwork(
                    title: title ?? "",
                    album: album,
                    artist: artist,
                    catalogIds: catalogIds,
                    imageData: artworkData,
                    sourceFormat: ArtworkExporter.detectFormat(artworkData)
                ))
            } catch {
                box.result = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        switch box.result {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        case .none:
            return nil
        }
    }
}
