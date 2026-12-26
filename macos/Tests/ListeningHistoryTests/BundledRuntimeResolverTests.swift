import Foundation
import XCTest
@testable import ListeningHistory

final class BundledRuntimeResolverTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("BundledRuntimeResolverTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempRoot = base
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        try super.tearDownWithError()
    }

    func testNilResourceURLReturnsNil() {
        XCTAssertNil(BundledRuntimeResolver.resolve(resourceURL: nil))
    }

    func testEmptyDirectoryReturnsNil() {
        XCTAssertNil(BundledRuntimeResolver.resolve(resourceURL: tempRoot))
    }

    func testNonExistentDirectoryReturnsNil() {
        let missing = tempRoot.appendingPathComponent("does-not-exist", isDirectory: true)
        XCTAssertNil(BundledRuntimeResolver.resolve(resourceURL: missing))
    }

    func testResolvesPython3AndAmstatsPackage() throws {
        let python3 = try createFile(at: "python/bin/python3", executable: true)
        try createFile(at: "analysis/amstats/__init__.py", executable: false)

        let resolved = BundledRuntimeResolver.resolve(resourceURL: tempRoot)

        let expectedAnalysis = tempRoot.standardizedFileURL.appendingPathComponent("analysis", isDirectory: true)
        let expectedPackage = expectedAnalysis.appendingPathComponent("amstats", isDirectory: true)
        XCTAssertEqual(
            resolved,
            BundledRuntime(
                pythonExecutable: python3.standardizedFileURL,
                analysisDirectory: expectedAnalysis,
                amstatsPackage: expectedPackage
            )
        )
    }

    func testFallsBackToPythonWhenPython3Missing() throws {
        let python = try createFile(at: "python/bin/python", executable: true)
        try createFile(at: "analysis/amstats/__init__.py", executable: false)

        let resolved = BundledRuntimeResolver.resolve(resourceURL: tempRoot)

        XCTAssertEqual(resolved?.pythonExecutable, python.standardizedFileURL)
        XCTAssertEqual(
            resolved?.analysisDirectory,
            tempRoot.standardizedFileURL.appendingPathComponent("analysis", isDirectory: true)
        )
        XCTAssertEqual(
            resolved?.amstatsPackage,
            tempRoot.standardizedFileURL
                .appendingPathComponent("analysis", isDirectory: true)
                .appendingPathComponent("amstats", isDirectory: true)
        )
    }

    func testPrefersPython3OverPythonWhenBothAreExecutable() throws {
        let python3 = try createFile(at: "python/bin/python3", executable: true)
        try createFile(at: "python/bin/python", executable: true)
        try createFile(at: "analysis/amstats/__init__.py", executable: false)

        let resolved = BundledRuntimeResolver.resolve(resourceURL: tempRoot)

        XCTAssertEqual(resolved?.pythonExecutable, python3.standardizedFileURL)
    }

    func testNonExecutablePython3ReturnsNilWhenNoFallbackExists() throws {
        try createFile(at: "python/bin/python3", executable: false)
        try createFile(at: "analysis/amstats/__init__.py", executable: false)

        XCTAssertNil(BundledRuntimeResolver.resolve(resourceURL: tempRoot))
    }

    func testNonExecutablePython3FallsBackToExecutablePython() throws {
        try createFile(at: "python/bin/python3", executable: false)
        let python = try createFile(at: "python/bin/python", executable: true)
        try createFile(at: "analysis/amstats/__init__.py", executable: false)

        let resolved = BundledRuntimeResolver.resolve(resourceURL: tempRoot)

        XCTAssertEqual(resolved?.pythonExecutable, python.standardizedFileURL)
    }

    func testMissingAmstatsInitReturnsNil() throws {
        try createFile(at: "python/bin/python3", executable: true)
        let amstatsDir = tempRoot.appendingPathComponent("analysis/amstats", isDirectory: true)
        try FileManager.default.createDirectory(at: amstatsDir, withIntermediateDirectories: true)

        XCTAssertNil(BundledRuntimeResolver.resolve(resourceURL: tempRoot))
    }

    func testDirectoryAtPython3PathReturnsNil() throws {
        let python3Dir = tempRoot.appendingPathComponent("python/bin/python3", isDirectory: true)
        try FileManager.default.createDirectory(at: python3Dir, withIntermediateDirectories: true)
        try createFile(at: "analysis/amstats/__init__.py", executable: false)

        XCTAssertNil(BundledRuntimeResolver.resolve(resourceURL: tempRoot))
    }

    func testDirectoryAtAmstatsInitPathReturnsNil() throws {
        try createFile(at: "python/bin/python3", executable: true)
        let initDir = tempRoot.appendingPathComponent("analysis/amstats/__init__.py", isDirectory: true)
        try FileManager.default.createDirectory(at: initDir, withIntermediateDirectories: true)

        XCTAssertNil(BundledRuntimeResolver.resolve(resourceURL: tempRoot))
    }

    func testResolvesRelativeSymlinkedPython3() throws {
        let target = try createFile(at: "python/bin/python3.13", executable: true)
        let symlink = tempRoot.appendingPathComponent("python/bin/python3", isDirectory: false)
        try FileManager.default.createSymbolicLink(atPath: symlink.path, withDestinationPath: target.lastPathComponent)
        try createFile(at: "analysis/amstats/__init__.py", executable: false)

        let resolved = BundledRuntimeResolver.resolve(resourceURL: tempRoot)

        XCTAssertEqual(resolved?.pythonExecutable, symlink.standardizedFileURL)
    }

    // MARK: - Helpers

    @discardableResult
    private func createFile(at relativePath: String, executable: Bool) throws -> URL {
        let url = tempRoot.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = Data("#!/bin/sh\n".utf8)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: data))
        let mode: NSNumber = executable ? 0o755 : 0o644
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }
}
