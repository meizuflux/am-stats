import XCTest
@testable import ListeningHistory

final class SnapshotCapturePrivacyTests: XCTestCase {
    @MainActor
    func testExplicitCaptureDirectoryAndScreenshotsAreOwnerOnly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-privacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let captureDir = root.appendingPathComponent("nested/captures", isDirectory: true)
        try SnapshotCapture.preparePrivateDirectory(captureDir)

        let dirMode = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: captureDir.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(dirMode.intValue & 0o777, 0o700)

        let pngURL = captureDir.appendingPathComponent("overview.png")
        let payload = Data([0x89, 0x50, 0x4E, 0x47])
        try SnapshotCapture.writePrivatePNG(payload, to: pngURL)
        XCTAssertEqual(try Data(contentsOf: pngURL), payload)

        let fileMode = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: pngURL.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(fileMode.intValue & 0o777, 0o600)

        // Existing explicit capture directories are also restricted to owner-only.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: captureDir.path)
        try SnapshotCapture.preparePrivateDirectory(captureDir)
        let restricted = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: captureDir.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(restricted.intValue & 0o777, 0o700)
    }

    @MainActor
    func testNewIntermediateDirectoriesAndOverwrittenScreenshotsStayOwnerOnly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-privacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let captureDir = root.appendingPathComponent("new/nested/captures", isDirectory: true)
        try SnapshotCapture.preparePrivateDirectory(captureDir)

        for directory in [
            root,
            root.appendingPathComponent("new", isDirectory: true),
            root.appendingPathComponent("new/nested", isDirectory: true),
            captureDir
        ] {
            let mode = try XCTUnwrap(
                FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
            )
            XCTAssertEqual(mode.intValue & 0o777, 0o700, "\(directory.path) should be owner-only")
        }

        let pngURL = captureDir.appendingPathComponent("overview.png")
        try Data([1, 2, 3]).write(to: pngURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: pngURL.path)

        let replacement = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try SnapshotCapture.writePrivatePNG(replacement, to: pngURL)
        XCTAssertEqual(try Data(contentsOf: pngURL), replacement)

        let fileMode = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: pngURL.path)[.posixPermissions] as? NSNumber
        )
        XCTAssertEqual(fileMode.intValue & 0o777, 0o600)

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: captureDir.path)
        XCTAssertEqual(leftovers, ["overview.png"], "Atomic private writes should not leave temp files")
    }
}
