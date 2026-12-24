import Darwin
import Foundation

public enum SnapshotWriteError: Error, Equatable {
    case directoryCreationFailed
    case encodingFailed
    case openFailed(Int32)
    case writeFailed(Int32)
    case syncFailed(Int32)
    case renameFailed(Int32)
}

public enum SnapshotWriter {
    /// Encodes the snapshot and writes it atomically with owner-only (`0600`) permissions.
    ///
    /// The JSON is written to a uniquely named temporary file in the destination directory,
    /// flushed to disk, then renamed over the destination. No partial file is left behind.
    public static func write(_ snapshot: MusicLibrarySnapshot, to destination: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do {
            data = try encoder.encode(snapshot)
        } catch {
            throw SnapshotWriteError.encodingFailed
        }
        try writeAtomically(data, to: destination)
    }

    public static func writeAtomically(_ data: Data, to destination: URL) throws {
        let fileManager = FileManager.default
        let directory = destination.deletingLastPathComponent()
        let directoryPath = directory.path
        var isDirectory: ObjCBool = false
        if !fileManager.fileExists(atPath: directoryPath, isDirectory: &isDirectory) {
            guard (try? fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )) != nil, fileManager.fileExists(atPath: directoryPath, isDirectory: &isDirectory),
            isDirectory.boolValue else {
                throw SnapshotWriteError.directoryCreationFailed
            }
        } else if !isDirectory.boolValue {
            throw SnapshotWriteError.directoryCreationFailed
        }

        let destinationPath = destination.path
        let tempPath = directoryPath + "/." + destination.lastPathComponent
            + ".tmp-\(getpid())-\(UUID().uuidString)"
        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw SnapshotWriteError.openFailed(errno) }

        var unlinked = false
        func cleanup() {
            if !unlinked {
                unlink(tempPath)
                unlinked = true
            }
        }

        var written = 0
        let failure: SnapshotWriteError? = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> SnapshotWriteError? in
            let base = raw.baseAddress
            while written < raw.count {
                let result = Darwin.write(fd, base!.advanced(by: written), raw.count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    return .writeFailed(errno)
                }
                written += result
            }
            return nil
        }
        if let failure {
            close(fd)
            cleanup()
            throw failure
        }
        if fsync(fd) != 0 {
            let code = errno
            close(fd)
            cleanup()
            throw SnapshotWriteError.syncFailed(code)
        }
        if close(fd) != 0 {
            let code = errno
            cleanup()
            throw SnapshotWriteError.writeFailed(code)
        }
        if rename(tempPath, destinationPath) != 0 {
            let code = errno
            cleanup()
            throw SnapshotWriteError.renameFailed(code)
        }
        unlinked = true

        // Flush the directory entry when possible; the rename has already succeeded.
        let directoryFD = open(directoryPath, O_RDONLY | O_CLOEXEC)
        if directoryFD >= 0 {
            _ = fsync(directoryFD)
            close(directoryFD)
        }
    }
}
