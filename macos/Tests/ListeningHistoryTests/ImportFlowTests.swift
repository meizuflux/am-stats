import AppKit
import DuckDB
import XCTest
import zlib
@testable import ListeningHistory


private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func withValue<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    var current: T { withValue { $0 } }
}

private final class MockImportRunner: ImportProcessRunning, @unchecked Sendable {
    struct Invocation {
        let command: ImportCommand
        let environment: [String: String]
    }

    private let lock = NSLock()
    private var _cancelled = false
    private var recorded: [Invocation] = []
    var handler: (@Sendable (ImportCommand, @escaping @Sendable (String) -> Void) throws -> Int32)?

    init(handler: (@Sendable (ImportCommand, @escaping @Sendable (String) -> Void) throws -> Int32)? = nil) {
        self.handler = handler
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }

    var invocations: [Invocation] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func run(
        _ command: ImportCommand,
        environment: [String: String],
        onOutput: @escaping @Sendable (String) -> Void
    ) throws -> Int32 {
        lock.lock()
        recorded.append(Invocation(command: command, environment: environment))
        let cancelled = _cancelled
        let handler = self.handler
        lock.unlock()
        if cancelled { throw ImportFailure.cancelled }
        return try handler?(command, onOutput) ?? 0
    }

    func cancel() {
        lock.lock()
        _cancelled = true
        lock.unlock()
    }
}

private func fixtureURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/synthetic_snapshot.json")
}

private func makeTempDirectory(_ label: String = "import-flow") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@discardableResult
private func makeFakeRepo(in parent: URL? = nil, includeVenv: Bool = true) throws -> URL {
    let root = try parent?.appendingPathComponent("repo-\(UUID().uuidString)", isDirectory: true)
        ?? makeTempDirectory("fake-repo")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("analysis/amstats"), withIntermediateDirectories: true)
    try Data("".utf8).write(to: root.appendingPathComponent("analysis/amstats/__init__.py"))
    try Data("".utf8).write(to: root.appendingPathComponent("justfile"))
    if includeVenv {
        let bin = root.appendingPathComponent("analysis/.venv/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let python = bin.appendingPathComponent("python")
        try Data("#!/bin/sh\n".utf8).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
    }
    return root
}

private func makeFakeExport(in parent: URL) throws -> URL {
    let export = parent.appendingPathComponent("export", isDirectory: true)
    let activity = export.appendingPathComponent("Apple Music Activity", isDirectory: true)
    try FileManager.default.createDirectory(at: activity, withIntermediateDirectories: true)
    try Data("".utf8).write(to: activity.appendingPathComponent("Apple Music Play Activity.csv"))
    try Data("".utf8).write(to: activity.appendingPathComponent("Apple Music Library Tracks.json.zip"))
    return export
}

private func flagValue(_ flag: String, in command: ImportCommand) -> String? {
    guard let index = command.arguments.firstIndex(of: flag), index + 1 < command.arguments.count else {
        return nil
    }
    return command.arguments[index + 1]
}

@MainActor private func findButton(in view: NSView, title: String) -> NSButton? {
    if let button = view as? NSButton, button.title == title { return button }
    for subview in view.subviews {
        if let found = findButton(in: subview, title: title) { return found }
    }
    return nil
}

private func writeJSONObject(_ object: [String: Any], to path: String) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    let url = URL(fileURLWithPath: path)
    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    try data.write(to: url)
}

private func writeCoreDatabase(
    to url: URL,
    snapshotID: String? = nil,
    includeSongs: Bool,
    includeLibrary: Bool,
    schemaVersion: String = "2"
) throws {
    let countRows: [V2DailyCountRow] = includeSongs
        ? [V2DailyCountRow(sourceDay: "2024-03-15", localDay: "2024-03-15", artist: "Artist A", title: "Song A", plays: 1, skips: 0, trackID: 1)]
        : []
    try DuckDBTestFixture.writeV2Database(
        to: url,
        snapshotID: snapshotID ?? UUID().uuidString,
        countRows: countRows
    )
    if schemaVersion != "2" || includeLibrary {
        var sql: [String] = []
        if schemaVersion != "2" {
            sql.append("UPDATE metadata SET value = '\(schemaVersion)' WHERE key = 'schema_version'")
        }
        if includeLibrary {
            sql.append("""
                CREATE TABLE library_summary (id INTEGER, tracks BIGINT);
                INSERT INTO library_summary VALUES (1, 0);
                CREATE TABLE library_playlist_summary (id INTEGER);
                INSERT INTO library_playlist_summary VALUES (1);
                CREATE TABLE library_listening_summary (id INTEGER);
                INSERT INTO library_listening_summary VALUES (1);
                CREATE TABLE library_limitations (position INTEGER PRIMARY KEY, limitation VARCHAR NOT NULL);
                CREATE TABLE library_stream_months (position INTEGER, month VARCHAR);
                INSERT OR REPLACE INTO metadata (key, value) VALUES ('library_playback_available', '1')
                """)
        }
        try DuckDBTestFixture.executeSQL(sql.joined(separator: ";\n"), on: url)
    }
}

/// Writes a valid v2 `listening.duckdb` generation into the staged output
/// directory (core reports live only in the database).
private func writeCoreGeneration(
    to directory: URL,
    snapshotID: String? = nil,
    through: String = "2024-03-15",
    includeLibraryInsights: Bool = true,
    malformedSongs: Bool = false,
    databaseSchemaVersion: String = "2",
    omitDatabase: Bool = false
) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if !omitDatabase {
        try writeCoreDatabase(
            to: directory.appendingPathComponent("listening.duckdb"),
            snapshotID: snapshotID,
            includeSongs: !malformedSongs,
            includeLibrary: includeLibraryInsights && !malformedSongs,
            schemaVersion: databaseSchemaVersion
        )
    }
}

private func emitJSON(_ object: [String: Any], onOutput: @escaping @Sendable (String) -> Void) {
    if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        onOutput(text)
    }
}

private func emitCoreEvents(
    onOutput: @escaping @Sendable (String) -> Void,
    through: String = "2024-03-15",
    includeLibraryInsights: Bool = true,
    libraryInsightsSkipped: Bool = false,
    songsFailed: Bool = false
) {
    let planStages: [[String: Any]] = [
        ["id": "preflight", "phase": "prepare", "title": "Checking export files", "optional": false, "enabled": true],
        ["id": "reconcile", "phase": "read", "title": "Reconciling listening history", "optional": false, "enabled": true],
        ["id": "songs", "phase": "read", "title": "Songs", "optional": false, "enabled": true],
        ["id": "library_insights", "phase": "merge", "title": "Library insights (optional)", "optional": true, "enabled": true]
    ]
    emitJSON(["v": 1, "type": "plan", "tsMs": 0, "mode": "core",
              "phases": ["prepare", "read", "merge", "build"], "stages": planStages], onOutput: onOutput)
    emitJSON(["v": 1, "type": "phase", "tsMs": 1, "phase": "prepare", "status": "active",
              "headline": "Preparing import", "detail": "Inspecting export files"], onOutput: onOutput)
    emitJSON(["v": 1, "type": "stage", "tsMs": 2, "stage": "preflight", "phase": "prepare", "status": "started"], onOutput: onOutput)
    emitJSON(["v": 1, "type": "stage", "tsMs": 3, "stage": "preflight", "phase": "prepare", "status": "done", "durationMs": 1, "cached": false], onOutput: onOutput)
    emitJSON(["v": 1, "type": "stage", "tsMs": 4, "stage": "reconcile", "phase": "read", "status": "started"], onOutput: onOutput)
    emitJSON(["v": 1, "type": "progress", "tsMs": 5, "phase": "read", "stage": "reconcile",
              "fraction": 0.5, "overallFraction": 0.3,
              "metric": ["label": "records read", "value": 10], "cached": false], onOutput: onOutput)
    emitJSON(["v": 1, "type": "log", "tsMs": 6, "level": "info", "stage": "reconcile",
              "message": "Reconciled listening events"], onOutput: onOutput)
    emitJSON(["v": 1, "type": "stage", "tsMs": 7, "stage": "reconcile", "phase": "read", "status": "done", "durationMs": 3, "cached": false], onOutput: onOutput)
    emitJSON(["v": 1, "type": "stage", "tsMs": 8, "stage": "songs", "phase": "read", "status": "started"], onOutput: onOutput)
    if songsFailed {
        emitJSON(["v": 1, "type": "stage", "tsMs": 9, "stage": "songs", "phase": "read", "status": "failed", "durationMs": 1, "reasonCode": "error"], onOutput: onOutput)
        emitJSON(["v": 1, "type": "error", "tsMs": 10, "phase": "read", "stage": "songs", "code": "songs_failed",
                  "message": "The Songs step failed.", "details": "synthetic songs failure", "recoverable": true], onOutput: onOutput)
        return
    }
    emitJSON(["v": 1, "type": "stage", "tsMs": 9, "stage": "songs", "phase": "read", "status": "done", "durationMs": 2, "cached": false], onOutput: onOutput)
    if includeLibraryInsights || libraryInsightsSkipped {
        emitJSON(["v": 1, "type": "stage", "tsMs": 10, "stage": "library_insights", "phase": "merge", "status": "started"], onOutput: onOutput)
        if libraryInsightsSkipped {
            emitJSON(["v": 1, "type": "stage", "tsMs": 11, "stage": "library_insights", "phase": "merge",
                      "status": "skipped", "durationMs": 1, "reasonCode": "missing_optional_file"], onOutput: onOutput)
            emitJSON(["v": 1, "type": "log", "tsMs": 12, "level": "warn", "stage": "library_insights",
                      "message": "Optional stage skipped: synthetic missing optional file"], onOutput: onOutput)
        } else {
            emitJSON(["v": 1, "type": "stage", "tsMs": 11, "stage": "library_insights", "phase": "merge",
                      "status": "done", "durationMs": 2, "cached": false], onOutput: onOutput)
        }
    }
    emitJSON(["v": 1, "type": "complete", "tsMs": 20, "summary": [
        "totalMilliseconds": 1000, "totalHours": 0.0, "distinctArtists": 1, "distinctSongs": 0,
        "distinctDays": 1, "startDate": "2024-03-15", "endDate": through, "cacheHits": 0,
        "skippedStages": libraryInsightsSkipped ? ["library_insights"] : [],
    ]], onOutput: onOutput)
}

private func coreImportHandler(
    through: String = "2024-03-15",
    includeLibraryInsights: Bool = true,
    malformedSongs: Bool = false,
    libraryInsightsSkipped: Bool = false,
    songsFailed: Bool = false,
    exitCode: Int32 = 0,
    databaseSchemaVersion: String = "2",
    omitDatabase: Bool = false
) -> @Sendable (ImportCommand, @escaping @Sendable (String) -> Void) throws -> Int32 {
    return { command, onOutput in
        guard command.id == "import",
              let outputDir = flagValue("--output-dir", in: command) else {
            return 1
        }
        let directory = URL(fileURLWithPath: outputDir)
        let snapshotID = flagValue("--snapshot-id", in: command)
        emitCoreEvents(
            onOutput: onOutput,
            through: through,
            includeLibraryInsights: includeLibraryInsights,
            libraryInsightsSkipped: libraryInsightsSkipped,
            songsFailed: songsFailed
        )
        if songsFailed {
            return exitCode == 0 ? 3 : exitCode
        }
        try writeCoreGeneration(
            to: directory,
            snapshotID: snapshotID,
            through: through,
            includeLibraryInsights: includeLibraryInsights && !libraryInsightsSkipped,
            malformedSongs: malformedSongs,
            databaseSchemaVersion: databaseSchemaVersion,
            omitDatabase: omitDatabase
        )
        return exitCode
    }
}

private func dashboardWritingHandler(through: String = "2024-03-15") -> @Sendable (ImportCommand, @escaping @Sendable (String) -> Void) throws -> Int32 {
    coreImportHandler(through: through)
}

private func generationDirectories(in dataDir: URL) -> [URL] {
    let snapshots = dataDir.appendingPathComponent("snapshots", isDirectory: true)
    let entries = (try? FileManager.default.contentsOfDirectory(
        at: snapshots,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    )) ?? []
    return entries.filter { SnapshotResolver.isGeneration($0) }
}

private func assertPublishedGeneration(
    _ dashboard: URL,
    in dataDir: URL,
    matching input: URL? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let standardized = dashboard.standardizedFileURL
    let generationDir = standardized.deletingLastPathComponent()
    XCTAssertEqual(standardized.lastPathComponent, "listening.duckdb", file: file, line: line)
    XCTAssertTrue(SnapshotResolver.isGeneration(generationDir), file: file, line: line)
    XCTAssertEqual(
        generationDir.deletingLastPathComponent().standardizedFileURL.path,
        dataDir.appendingPathComponent("snapshots").standardizedFileURL.path,
        file: file,
        line: line
    )
    XCTAssertEqual(
        try SnapshotGeneration.current(in: dataDir, matching: input).standardizedFileURL.path,
        standardized.path,
        file: file,
        line: line
    )
    XCTAssertEqual(
        try SnapshotGeneration.checkedDashboard(in: generationDir, matching: input).standardizedFileURL.path,
        standardized.path,
        file: file,
        line: line
    )
}

private func makeService(repo: URL, python: PythonRunner? = nil) throws -> ImportService {
    let runner = python ?? .virtualEnvironment(
        python: repo.appendingPathComponent("analysis/.venv/bin/python")
    )
    return ImportService(
        repoRoot: repo,
        python: runner,
        baseEnvironment: ["PATH": "/usr/bin:/bin"],
        fallbackDirectories: []
    )
}


final class LaunchOptionsTests: XCTestCase {
    func testPositionalSnapshotAndDefaults() {
        let options = LaunchOptions(args: ["ListeningHistory", "/tmp/dashboard.json"])
        XCTAssertEqual(options.snapshotPath, "/tmp/dashboard.json")
        XCTAssertNil(options.parseError)
        XCTAssertFalse(options.verify)
        XCTAssertNil(options.captureDir)
        XCTAssertNil(options.inputPath)
        XCTAssertNil(options.dataDir)
        XCTAssertFalse(options.generate)
        XCTAssertFalse(options.noGenerate)
        XCTAssertFalse(options.importOnly)
    }

    func testAllFlagsInAnyOrder() {
        let options = LaunchOptions(args: [
            "ListeningHistory",
            "--verify",
            "--input", "temp",
            "--data-dir", "local/out",
            "--capture-dir", "/tmp/caps",
            "--generate",
            "--import-only"
        ])
        XCTAssertNil(options.parseError)
        XCTAssertTrue(options.verify)
        XCTAssertEqual(options.inputPath, "temp")
        XCTAssertEqual(options.dataDir, "local/out")
        XCTAssertEqual(options.captureDir, "/tmp/caps")
        XCTAssertTrue(options.generate)
        XCTAssertFalse(options.noGenerate)
        XCTAssertTrue(options.importOnly)
        XCTAssertNil(options.snapshotPath)
    }

    func testSnapshotFlagAndEqualsForms() {
        let options = LaunchOptions(args: [
            "ListeningHistory",
            "--snapshot=/tmp/a.json",
            "--input=temp",
            "--data-dir=/tmp/out",
            "--capture-dir=/tmp/caps"
        ])
        XCTAssertNil(options.parseError)
        XCTAssertEqual(options.snapshotPath, "/tmp/a.json")
        XCTAssertEqual(options.inputPath, "temp")
        XCTAssertEqual(options.dataDir, "/tmp/out")
        XCTAssertEqual(options.captureDir, "/tmp/caps")
    }

    func testSnapshotFlagWithSeparateValueAndPositionalOrder() {
        let options = LaunchOptions(args: ["ListeningHistory", "--no-generate", "--snapshot", "/tmp/x.json"])
        XCTAssertNil(options.parseError)
        XCTAssertEqual(options.snapshotPath, "/tmp/x.json")
        XCTAssertTrue(options.noGenerate)
    }

    func testSystemSingleDashArgumentIsIgnored() {
        let options = LaunchOptions(args: ["ListeningHistory", "-psn_0_12345", "--verify"])
        XCTAssertNil(options.parseError)
        XCTAssertTrue(options.verify)
        XCTAssertNil(options.snapshotPath)
    }

    func testInvalidCombosAndMissingValues() {
        XCTAssertNotNil(LaunchOptions(args: ["app", "--generate", "--no-generate"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--import-only", "--no-generate"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--unknown"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--snapshot"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--input"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--data-dir"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--capture-dir"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--snapshot="]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "/tmp/a.json", "/tmp/b.json"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--help"]).parseError)
    }
}


final class ImportResolutionTests: XCTestCase {
    func testRepoRootFromEnvironmentWins() throws {
        let envRepo = try makeFakeRepo()
        let cwdRepo = try makeFakeRepo()
        defer {
            try? FileManager.default.removeItem(at: envRepo)
            try? FileManager.default.removeItem(at: cwdRepo)
        }
        let nested = cwdRepo.appendingPathComponent("macos/deep", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let resolved = RepoRootResolver.resolve(
            environment: ["AM_STATS_ROOT": envRepo.path],
            cwd: nested,
            executablePath: nil
        )
        XCTAssertEqual(resolved?.resolvingSymlinksInPath().path, envRepo.resolvingSymlinksInPath().path)
    }

    func testRepoRootFromCwdWalkUpAndExecutableWalkUp() throws {
        let repo = try makeFakeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let nested = repo.appendingPathComponent("macos/Sources/ListeningHistory", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let fromCwd = RepoRootResolver.resolve(environment: [:], cwd: nested, executablePath: nil)
        XCTAssertEqual(fromCwd?.resolvingSymlinksInPath().path, repo.resolvingSymlinksInPath().path)

        let unrelated = try makeTempDirectory("unrelated")
        defer { try? FileManager.default.removeItem(at: unrelated) }
        let executable = repo.appendingPathComponent("macos/.build/release/ListeningHistory")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("bin".utf8).write(to: executable)
        let fromExecutable = RepoRootResolver.resolve(
            environment: [:],
            cwd: unrelated,
            executablePath: executable.path
        )
        XCTAssertEqual(fromExecutable?.resolvingSymlinksInPath().path, repo.resolvingSymlinksInPath().path)

        let binDir = unrelated.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let otherExecutable = binDir.appendingPathComponent("tool")
        try Data("bin".utf8).write(to: otherExecutable)
        XCTAssertNil(RepoRootResolver.resolve(
            environment: [:],
            cwd: unrelated,
            executablePath: otherExecutable.path
        ))
    }

    func testWalkUpAlwaysTerminatesAtRootAndIsBounded() {
        let fromRoot = RepoRootResolver.walkUp(from: URL(fileURLWithPath: "/"))
        XCTAssertEqual(fromRoot.map(\.path), ["/"])
        let deep = RepoRootResolver.walkUp(from: URL(fileURLWithPath: "/a/b/c/d/e/f/g/h/i/j/k"))
        XCTAssertEqual(deep.last?.path, "/")
        XCTAssertLessThanOrEqual(deep.count, 512)
        let relative = RepoRootResolver.walkUp(from: URL(fileURLWithPath: "relative/path"))
        XCTAssertLessThanOrEqual(relative.count, 512)
        // Non-existent start paths are trimmed to their parent before the walk.
        let bounded = RepoRootResolver.walkUp(from: URL(fileURLWithPath: "/a/b/c/d/e"), maxDepth: 3)
        XCTAssertEqual(bounded.count, 3)
        XCTAssertEqual(bounded.map(\.path), ["/a/b/c/d", "/a/b/c", "/a/b"])
    }

    func testPythonRunnerPrefersVenvThenUVAndFallbacks() throws {
        let repo = try makeFakeRepo(includeVenv: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        let venv = PythonRunnerResolver.resolve(
            repoRoot: repo,
            environment: ["PATH": "/usr/bin:/bin"],
            fallbackDirectories: []
        )
        guard case .virtualEnvironment(let python) = venv else {
            return XCTFail("Expected venv python")
        }
        XCTAssertEqual(python.path, repo.appendingPathComponent("analysis/.venv/bin/python").path)

        let noVenv = try makeFakeRepo(includeVenv: false)
        let bin = try makeTempDirectory("fake-bin")
        defer {
            try? FileManager.default.removeItem(at: noVenv)
            try? FileManager.default.removeItem(at: bin)
        }
        let fakeUV = bin.appendingPathComponent("uv")
        try Data("#!/bin/sh\n".utf8).write(to: fakeUV)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeUV.path)

        let fromPath = PythonRunnerResolver.resolve(
            repoRoot: noVenv,
            environment: ["PATH": bin.path],
            fallbackDirectories: []
        )
        guard case .uv(let pathUV) = fromPath else {
            return XCTFail("Expected uv on PATH")
        }
        XCTAssertEqual(pathUV.path, fakeUV.path)

        let fromFallback = PythonRunnerResolver.resolve(
            repoRoot: noVenv,
            environment: ["PATH": "/usr/bin:/bin"],
            fallbackDirectories: [bin.path]
        )
        guard case .uv(let fallbackUV) = fromFallback else {
            return XCTFail("Expected uv from fallback directory")
        }
        XCTAssertEqual(fallbackUV.path, fakeUV.path)

        XCTAssertNil(PythonRunnerResolver.resolve(
            repoRoot: noVenv,
            environment: ["PATH": "/usr/bin:/bin"],
            fallbackDirectories: []
        ))
    }

    func testExportFolderInspector() throws {
        let root = try makeTempDirectory("inspect")
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertFalse(ExportFolderInspector.looksLikeAppleMusicExport(empty))
        XCTAssertFalse(ExportFolderInspector.inspect(empty).isValid)
        XCTAssertEqual(ExportFolderInspector.inspect(empty).missingRequiredFiles.count, 2)

        let export = try makeFakeExport(in: root)
        XCTAssertTrue(ExportFolderInspector.looksLikeAppleMusicExport(export))
        let inspection = ExportFolderInspector.inspect(export)
        XCTAssertTrue(inspection.isValid)
        XCTAssertFalse(inspection.isArchive)
        XCTAssertTrue(inspection.foundFiles.contains(ExportFolderInspector.playActivityCSVName))
        XCTAssertTrue(inspection.foundFiles.contains(ExportFolderInspector.tracksArchiveName))
        XCTAssertTrue(inspection.missingRequiredFiles.isEmpty)
        XCTAssertFalse(inspection.message.isEmpty)
        XCTAssertFalse(ExportFolderInspector.looksLikeAppleMusicExport(export.appendingPathComponent("Apple Music Activity/Apple Music Play Activity.csv")))

        let incomplete = root.appendingPathComponent("incomplete/Apple Music Activity", isDirectory: true)
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
        try Data("".utf8).write(to: incomplete.appendingPathComponent("Apple Music Play Activity.csv"))
        XCTAssertFalse(ExportFolderInspector.looksLikeAppleMusicExport(root.appendingPathComponent("incomplete")))
        let incompleteInspection = ExportFolderInspector.inspect(root.appendingPathComponent("incomplete"))
        XCTAssertEqual(incompleteInspection.missingRequiredFiles, [ExportFolderInspector.tracksArchiveName])

        func writeStoredZip(entries: [(name: String, data: Data)], to url: URL) throws {
            var archive = Data()
            var central = Data()
            func appendU16(_ d: inout Data, _ v: UInt16) { var le = v.littleEndian; Swift.withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
            func appendU32(_ d: inout Data, _ v: UInt32) { var le = v.littleEndian; Swift.withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
            for entry in entries {
                let nameData = Data(entry.name.utf8)
                let crc = entry.data.withUnsafeBytes { buf -> UInt32 in
                    let base = buf.bindMemory(to: Bytef.self).baseAddress
                    return UInt32(truncatingIfNeeded: zlib.crc32(0, base, uInt(entry.data.count)))
                }
                let size = UInt32(entry.data.count)
                let offset = UInt32(archive.count)
                appendU32(&archive, 0x04034b50); appendU16(&archive, 20); appendU16(&archive, 0); appendU16(&archive, 0)
                appendU16(&archive, 0); appendU16(&archive, 0); appendU32(&archive, crc); appendU32(&archive, size); appendU32(&archive, size)
                appendU16(&archive, UInt16(nameData.count)); appendU16(&archive, 0)
                archive.append(nameData); archive.append(entry.data)
                appendU32(&central, 0x02014b50); appendU16(&central, 20); appendU16(&central, 20); appendU16(&central, 0); appendU16(&central, 0)
                appendU16(&central, 0); appendU16(&central, 0); appendU32(&central, crc); appendU32(&central, size); appendU32(&central, size)
                appendU16(&central, UInt16(nameData.count)); appendU16(&central, 0); appendU16(&central, 0); appendU16(&central, 0)
                appendU16(&central, 0); appendU32(&central, 0); appendU32(&central, offset)
                central.append(nameData)
            }
            let centralOffset = UInt32(archive.count)
            archive.append(central)
            appendU32(&archive, 0x06054b50); appendU16(&archive, 0); appendU16(&archive, 0)
            appendU16(&archive, UInt16(entries.count)); appendU16(&archive, UInt16(entries.count))
            appendU32(&archive, UInt32(central.count)); appendU32(&archive, centralOffset); appendU16(&archive, 0)
            try archive.write(to: url)
        }

        // ZIP archives are inspected by names without extracting listening data.
        let zipURL = root.appendingPathComponent("export.zip")
        try writeStoredZip(entries: [
            ("Apple Music Activity/\(ExportFolderInspector.playActivityCSVName)", Data()),
            ("Apple Music Activity/\(ExportFolderInspector.tracksArchiveName)", Data())
        ], to: zipURL)
        XCTAssertTrue(ExportFolderInspector.looksLikeAppleMusicExport(zipURL))
        let archiveInspection = ExportFolderInspector.inspect(zipURL)
        XCTAssertTrue(archiveInspection.isValid)
        XCTAssertTrue(archiveInspection.isArchive)
        XCTAssertTrue(archiveInspection.foundFiles.contains(ExportFolderInspector.playActivityCSVName))

        let corruptZip = root.appendingPathComponent("corrupt.zip")
        try Data("not a zip".utf8).write(to: corruptZip)
        let corruptInspection = ExportFolderInspector.inspect(corruptZip)
        XCTAssertFalse(corruptInspection.isValid)
        XCTAssertTrue(corruptInspection.isArchive)
        XCTAssertEqual(corruptInspection.missingRequiredFiles.count, 2)

        // Nested wrapper ZIPs (like Apple privacy exports) are inspected safely without unpacking.
        let wrapperZip = root.appendingPathComponent("wrapper.zip")
        try writeStoredZip(entries: [
            ("Wrapper/Apple_Media_Services.zip", try Data(contentsOf: zipURL))
        ], to: wrapperZip)
        let wrapperInspection = ExportFolderInspector.inspect(wrapperZip)
        XCTAssertTrue(wrapperInspection.isValid)
        XCTAssertTrue(wrapperInspection.isArchive)
        XCTAssertTrue(wrapperInspection.foundFiles.contains(ExportFolderInspector.playActivityCSVName))
        XCTAssertTrue(wrapperInspection.foundFiles.contains(ExportFolderInspector.tracksArchiveName))

        // Unrelated nested ZIP must not falsely validate.
        let otherInnerZip = root.appendingPathComponent("other.zip")
        try writeStoredZip(entries: [("notes.txt", Data("hello".utf8))], to: otherInnerZip)
        let unrelatedWrapperZip = root.appendingPathComponent("unrelated-wrapper.zip")
        try writeStoredZip(entries: [("other.zip", try Data(contentsOf: otherInnerZip))], to: unrelatedWrapperZip)
        XCTAssertFalse(ExportFolderInspector.inspect(unrelatedWrapperZip).isValid)

        let music = root.appendingPathComponent("Apple Media Services Information Part 1 of 2.zip")
        let other = root.appendingPathComponent("Apple Media Services Information Part 2 of 2.zip")
        try FileManager.default.copyItem(at: wrapperZip, to: music)
        try writeStoredZip(entries: [("Game Center/other.csv", Data())], to: other)
        let selected = try XCTUnwrap(ExportFolderInspector.inspectSelection([other, music]))
        XCTAssertEqual(selected.input, music)
        XCTAssertTrue(selected.inspection.isValid)
        XCTAssertTrue(try XCTUnwrap(ExportFolderInspector.inspectSelection([music, other])).inspection.isValid)
        let renamed = try XCTUnwrap(ExportFolderInspector.inspectSelection([unrelatedWrapperZip, wrapperZip]))
        XCTAssertTrue(renamed.inspection.isValid)
        XCTAssertEqual(renamed.input, wrapperZip)
        let plays = root.appendingPathComponent("first.zip")
        let library = root.appendingPathComponent("something else.zip")
        try writeStoredZip(entries: [(ExportFolderInspector.playActivityCSVName, Data())], to: plays)
        try writeStoredZip(entries: [(ExportFolderInspector.tracksArchiveName, Data())], to: library)
        let split = try XCTUnwrap(ExportFolderInspector.inspectSelection([library, unrelatedWrapperZip, plays]))
        XCTAssertTrue(split.inspection.isValid)
        XCTAssertEqual(split.input, plays)
        XCTAssertEqual(split.additionalInputs, [library])
        XCTAssertTrue(try XCTUnwrap(ExportFolderInspector.inspectSelection([plays, music])).inspection.isValid)
        let multiple = try XCTUnwrap(ExportFolderInspector.inspectSelection([zipURL, wrapperZip]))
        XCTAssertFalse(multiple.inspection.isValid)
        XCTAssertEqual(multiple.inspection.message, "please only import one export")
        try Data(contentsOf: wrapperZip).write(to: other)
        XCTAssertFalse(try XCTUnwrap(ExportFolderInspector.inspectSelection([music, other])).inspection.isValid)
    }

    func testProgressProtocolDecodesAllV1Events() throws {
        let lines = [
            #"{"v":1,"type":"plan","tsMs":0,"mode":"core","phases":["prepare","read","merge","build"],"stages":[{"id":"preflight","phase":"prepare","title":"Checking export files","tier":"core","optional":false,"enabled":true}]}"#,
            #"{"v":1,"type":"phase","tsMs":140,"phase":"read","status":"active","headline":"Reading listening history","detail":"Scanning play activity and library tracks"}"#,
            #"{"v":1,"type":"progress","tsMs":260,"phase":"read","stage":"reconcile","fraction":0.62,"overallFraction":0.41,"metric":{"label":"records read","value":18420,"total":29700},"cached":false}"#,
            #"{"v":1,"type":"stage","tsMs":480,"stage":"library_insights","phase":"merge","status":"done","durationMs":92,"cached":true}"#,
            #"{"v":1,"type":"log","tsMs":481,"level":"info","stage":"reconcile","message":"Reconciled 18,420 activity events"}"#,
            #"{"v":1,"type":"complete","tsMs":840,"summary":{"totalMilliseconds":13280400000,"totalHours":3689,"distinctArtists":2812,"distinctSongs":8328,"distinctDays":1420,"startDate":"2019-06-01","endDate":"2026-12-20","cacheHits":2,"skippedStages":["music_library"]}}"#,
            #"{"v":1,"type":"error","tsMs":120,"phase":"prepare","stage":"preflight","code":"missing_play_activity","message":"Apple Music Play Activity.csv was not found in this export.","details":"Found: Apple Music Library Tracks.json.zip\nMissing: Apple Music Play Activity.csv","recoverable":true}"#
        ]
        let decoder = JSONDecoder()
        let events = try lines.map { try decoder.decode(ImportProgressEvent.self, from: Data($0.utf8)) }
        XCTAssertEqual(events.map(\.typeName), ["plan", "phase", "progress", "stage", "log", "complete", "error"])
        XCTAssertEqual(events[0].type, .plan)
        XCTAssertEqual(events[0].mode, "core")
        XCTAssertEqual(events[0].stages?.first?.id, "preflight")
        XCTAssertEqual(events[0].stages?.first?.tier, "core")
        XCTAssertEqual(events[2].type, .progress)
        XCTAssertEqual(try XCTUnwrap(events[2].fraction), 0.62, accuracy: 0.0001)
        XCTAssertEqual(events[2].metric?.value, 18420)
        XCTAssertEqual(events[2].metric?.total, 29700)
        XCTAssertEqual(events[3].stageStatus, .done)
        XCTAssertEqual(events[3].cached, true)
        let summary = try XCTUnwrap(events[5].summary)
        XCTAssertEqual(summary.distinctArtists, 2812)
        XCTAssertEqual(summary.cacheHits, 2)
        XCTAssertEqual(summary.skippedStages, ["music_library"])
        let error = try XCTUnwrap(events[6].structuredError)
        XCTAssertEqual(error.code, "missing_play_activity")
        XCTAssertTrue(error.recoverable)
        // Live plan_stages() frames omit optional tier and cacheHits fields.
        let livePlan = #"{"v":1,"type":"plan","tsMs":0,"mode":"core","phases":["prepare","read","merge","build"],"stages":[{"id":"preflight","phase":"prepare","title":"Checking export files","optional":false,"enabled":true}]}"#
        let decodedLivePlan = try decoder.decode(ImportProgressEvent.self, from: Data(livePlan.utf8))
        XCTAssertEqual(decodedLivePlan.type, .plan)
        XCTAssertEqual(decodedLivePlan.stages?.first?.id, "preflight")
        XCTAssertNil(decodedLivePlan.stages?.first?.tier)

        // Encoding round-tripped events stays decodable and preserves the type.
        let encoded = try JSONEncoder().encode(events[2])
        let decoded = try decoder.decode(ImportProgressEvent.self, from: encoded)
        XCTAssertEqual(decoded, events[2])
    }
}


final class ImportServiceTests: XCTestCase {
    private func manifestVersion(of dashboard: URL) throws -> Int {
        let data = try Data(contentsOf: dashboard.deletingLastPathComponent().appendingPathComponent("manifest.json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(object["version"] as? Int)
    }

    func testUnavailableMusicLibraryDoesNotBlockImport() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = ImportService(
            repoRoot: repo,
            python: .virtualEnvironment(python: repo.appendingPathComponent("analysis/.venv/bin/python")),
            musicLibraryExport: { _ in throw CocoaError(.fileReadNoPermission) }
        )
        let runner = MockImportRunner(handler: coreImportHandler())
        let output = LockedBox<[String]>([])
        let dashboard = try service.runPipeline(input: input, dataDir: dataDir, runner: runner, onOutput: { line in
            output.withValue { $0.append(line) }
        })
        let command = try XCTUnwrap(runner.invocations.first?.command)
        XCTAssertEqual(command.id, "import")
        XCTAssertNil(flagValue("--music-library", in: command))
        XCTAssertTrue(output.current.contains("Music library unavailable; continuing with export metadata."))
        try assertPublishedGeneration(dashboard, in: dataDir, matching: input)
        XCTAssertEqual(try manifestVersion(of: dashboard), 3)
    }

    func testPlaylistArtworkRunsInSinglePipelineProcessAndForwardsPrepareEvents() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = ImportService(
            repoRoot: repo,
            python: .virtualEnvironment(python: repo.appendingPathComponent("analysis/.venv/bin/python")),
            exportPlaylistArtwork: true
        )
        let core = coreImportHandler()
        let runner = MockImportRunner { command, onLine in
            emitJSON(["v": 1, "type": "stage", "tsMs": 1, "stage": "library_artwork", "phase": "prepare", "status": "started"], onOutput: onLine)
            emitJSON(["v": 1, "type": "stage", "tsMs": 2, "stage": "library_artwork", "phase": "prepare", "status": "done", "durationMs": 1], onOutput: onLine)
            emitJSON(["v": 1, "type": "stage", "tsMs": 3, "stage": "playlist_artwork", "phase": "prepare", "status": "started"], onOutput: onLine)
            emitJSON(["v": 1, "type": "log", "tsMs": 4, "level": "info", "stage": "playlist_artwork", "message": "Playlist artwork: checked=1 saved=0 skipped_existing=0 no_custom_art=0 missing=0 errors=1"], onOutput: onLine)
            emitJSON(["v": 1, "type": "stage", "tsMs": 5, "stage": "playlist_artwork", "phase": "prepare", "status": "skipped", "durationMs": 2, "reasonCode": "missing_optional_file"], onOutput: onLine)
            emitJSON(["v": 1, "type": "stage", "tsMs": 6, "stage": "artist_artwork", "phase": "prepare", "status": "started"], onOutput: onLine)
            emitJSON(["v": 1, "type": "stage", "tsMs": 7, "stage": "artist_artwork", "phase": "prepare", "status": "done", "durationMs": 1], onOutput: onLine)
            return try core(command, onLine)
        }
        let events = LockedBox<[ImportProgressEvent]>([])
        let progressSteps = LockedBox<[String]>([])
        let dashboard = try service.runPipeline(
            input: input,
            dataDir: dataDir,
            runner: runner,
            onProgress: { step in progressSteps.withValue { $0.append(step.stepID) } },
            onEvent: { event in events.withValue { $0.append(event) } }
        )
        let invokedIDs = runner.invocations.map { $0.command.id }
        XCTAssertEqual(invokedIDs, ["import"])
        let importCmd = try XCTUnwrap(runner.invocations.first?.command)
        let artworkDir = try XCTUnwrap(flagValue("--artwork-dir", in: importCmd))
        XCTAssertTrue(artworkDir.hasSuffix("/artwork"))
        let skipped = events.current.contains { event in
            event.type == .stage
                && event.stage == "playlist_artwork"
                && event.phase == .prepare
                && event.stageStatus == .skipped
        }
        XCTAssertTrue(skipped)
        XCTAssertFalse(progressSteps.current.contains("library_artwork"))
        XCTAssertFalse(progressSteps.current.contains("playlist_artwork"))
        XCTAssertFalse(progressSteps.current.contains("artist_artwork"))
        try assertPublishedGeneration(dashboard, in: dataDir, matching: input)
    }

    func testRunPipelineEmitsMonotonicTimestampsAcrossPrepareAndPythonEvents() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = ImportService(
            repoRoot: repo,
            python: .virtualEnvironment(python: repo.appendingPathComponent("analysis/.venv/bin/python")),
            musicLibraryExport: { destination in
                Thread.sleep(forTimeInterval: 0.01)
                try Data("{\"schemaVersion\":1,\"tracks\":[]}".utf8).write(to: destination)
            },
            exportPlaylistArtwork: true
        )
        let core = coreImportHandler()
        let runner = MockImportRunner { command, onLine in
            return try core(command, onLine)
        }
        let events = LockedBox<[ImportProgressEvent]>([])
        _ = try service.runPipeline(
            input: input,
            dataDir: dataDir,
            runner: runner,
            onEvent: { event in events.withValue { $0.append(event) } }
        )
        XCTAssertEqual(runner.invocations.map(\.command.id), ["import"])
        XCTAssertTrue(
            flagValue("--artwork-dir", in: runner.invocations[0].command)?.hasSuffix("/artwork") == true
        )
        let recorded = events.current
        XCTAssertGreaterThan(recorded.count, 5)
        for index in 1..<recorded.count {
            XCTAssertGreaterThanOrEqual(
                recorded[index].tsMs,
                recorded[index - 1].tsMs,
                "Expected monotonic tsMs at index \(index): \(recorded[index - 1].typeName)(\(recorded[index - 1].tsMs)) -> \(recorded[index].typeName)(\(recorded[index].tsMs))"
            )
        }
        let planEvent = try XCTUnwrap(recorded.first { $0.type == .plan })
        XCTAssertGreaterThan(planEvent.tsMs, 0)
    }

    func testMusicSnapshotIsPassedToPipelineAndRemoved() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = ImportService(
            repoRoot: repo,
            python: .virtualEnvironment(python: repo.appendingPathComponent("analysis/.venv/bin/python")),
            musicLibraryExport: { url in try Data("{}".utf8).write(to: url) }
        )
        let runner = MockImportRunner(handler: coreImportHandler())
        let dashboard = try service.runPipeline(input: input, dataDir: dataDir, runner: runner)
        let command = try XCTUnwrap(runner.invocations.first?.command)
        let snapshot = try XCTUnwrap(flagValue("--music-library", in: command))
        XCTAssertTrue(snapshot.hasSuffix("music-library-temporary.json"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot))
        XCTAssertNil(flagValue("--itunes-cache", in: command))
        let generation = dashboard.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: generation.appendingPathComponent("music-library-temporary.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: generation.appendingPathComponent("reconciliation.json").path))
        try assertPublishedGeneration(dashboard, in: dataDir, matching: input)
        XCTAssertEqual(try manifestVersion(of: dashboard), 3)
    }

    func testITunesLookupCacheInDataDirIsPassedToPipeline() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let cacheURL = dataDir.appendingPathComponent("itunes-lookup/cache.json")
        try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: cacheURL)
        let service = try makeService(repo: repo)
        let runner = MockImportRunner(handler: coreImportHandler())
        let output = LockedBox<[String]>([])
        let dashboard = try service.runPipeline(input: input, dataDir: dataDir, runner: runner, onOutput: { line in
            output.withValue { $0.append(line) }
        })
        let command = try XCTUnwrap(runner.invocations.first?.command)
        let passedCache = try XCTUnwrap(flagValue("--itunes-cache", in: command))
        XCTAssertEqual(
            URL(fileURLWithPath: passedCache).standardizedFileURL.path,
            cacheURL.standardizedFileURL.path
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))
        XCTAssertTrue(output.current.contains("iTunes lookup cache available for artist and genre matching."))
        try assertPublishedGeneration(dashboard, in: dataDir, matching: input)
    }

    func testCommandPlanUsesSingleProcessCorePipeline() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)
        let commands = service.commands(input: input, dataDir: dataDir)

        XCTAssertEqual(commands.map(\.id), ["import"])
        XCTAssertEqual(commands.map(\.isOptional), [false])
        let python = repo.appendingPathComponent("analysis/.venv/bin/python").path
        let inputPath = input.standardizedFileURL.path
        let dataPath = dataDir.standardizedFileURL.path
        XCTAssertEqual(commands[0].executable, python)
        XCTAssertEqual(commands[0].arguments, [
            "-m", "amstats.import_pipeline",
            "--input", inputPath,
            "--output-dir", dataPath,
            "--progress-jsonl", "-"
        ])

        let music = input.appendingPathComponent("music.json")
        let cache = input.appendingPathComponent("cache.json")
        let artworkDir = input.appendingPathComponent("artwork", isDirectory: true)
        let withSupplements = service.commands(
            input: input, dataDir: dataDir, musicLibrary: music, itunesCache: cache, artworkDir: artworkDir
        )
        XCTAssertEqual(flagValue("--music-library", in: withSupplements[0]), music.path)
        XCTAssertEqual(flagValue("--itunes-cache", in: withSupplements[0]), cache.path)
        XCTAssertEqual(flagValue("--artwork-dir", in: withSupplements[0]), artworkDir.standardizedFileURL.path)
    }

    func testUVCommandUsesPipelineModuleAndEnvironmentIsOffline() throws {
        let repo = try makeFakeRepo(includeVenv: false)
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let uv = URL(fileURLWithPath: "/opt/homebrew/bin/uv")
        let service = ImportService(
            repoRoot: repo,
            python: .uv(executable: uv),
            baseEnvironment: ["PATH": "/usr/bin:/bin"],
            fallbackDirectories: ["/opt/homebrew/bin", "/usr/local/bin"]
        )
        let commands = service.commands(input: input, dataDir: dataDir)
        let analysis = repo.appendingPathComponent("analysis").path
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(Array(commands[0].arguments.prefix(7)), [
            "run", "--project", analysis, "--frozen", "python", "-m", "amstats.import_pipeline"
        ])
        XCTAssertEqual(commands[0].executable, uv.path)
        XCTAssertFalse(commands[0].arguments.contains("--extra"))
        let env = service.processEnvironment
        XCTAssertEqual(env["UV_OFFLINE"], "1")
        XCTAssertEqual(env["PYTHONPATH"], analysis)
        XCTAssertTrue(env["PATH"]?.contains("/opt/homebrew/bin") == true)
        XCTAssertTrue(env["PATH"]?.contains("/usr/local/bin") == true)
        XCTAssertTrue(env["PATH"]?.contains("/usr/bin:/bin") == true)
    }

    func testRunPipelineStreamsJSONLEventsOptionalSkipAndCallbacks() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)
        let runner = MockImportRunner(handler: coreImportHandler(
            includeLibraryInsights: false,
            libraryInsightsSkipped: true
        ))
        let outputs = LockedBox<[String]>([])
        let progress = LockedBox<[String]>([])
        let eventTypes = LockedBox<[String]>([])
        let skippedCodes = LockedBox<[String]>([])
        let onOutput: @Sendable (String) -> Void = { line in outputs.withValue { $0.append(line) } }
        let onProgress: @Sendable (ImportProgress) -> Void = { item in
            progress.withValue { $0.append("\(item.stepNumber)/\(item.total):\(item.stepID)") }
        }
        let onEvent: @Sendable (ImportProgressEvent) -> Void = { event in
            eventTypes.withValue { $0.append(event.typeName) }
            if event.type == .stage, let code = event.reasonCode?.rawValue {
                skippedCodes.withValue { $0.append(code) }
            }
        }
        let dashboard = try service.runPipeline(
            input: input,
            dataDir: dataDir,
            runner: runner,
            onProgress: onProgress,
            onOutput: onOutput,
            onEvent: onEvent
        )
        try assertPublishedGeneration(dashboard, in: dataDir, matching: input)
        let generationDir = dashboard.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: generationDir.appendingPathComponent("discovery.json").path))
        XCTAssertEqual(runner.invocations.map(\.command.id), ["import"])
        XCTAssertEqual(progress.current, [
            "1/4:preflight", "2/4:reconcile", "3/4:songs", "4/4:library_insights"
        ])
        XCTAssertTrue(eventTypes.current.contains("plan"))
        XCTAssertTrue(eventTypes.current.contains("progress"))
        XCTAssertTrue(eventTypes.current.contains("complete"))
        XCTAssertEqual(skippedCodes.current, ["missing_optional_file"])
        XCTAssertTrue(outputs.current.contains("Reconciled listening events"))
        XCTAssertTrue(outputs.current.contains(where: { $0.contains("Optional stage skipped:") }))
        XCTAssertEqual(runner.invocations.first?.environment["UV_OFFLINE"], "1")
    }

    func testStagedValidationRequiresLibraryTablesWhenLibraryStageSucceeded() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)
        let runner = MockImportRunner { command, onOutput in
            guard let outputDir = flagValue("--output-dir", in: command) else { return 1 }
            let directory = URL(fileURLWithPath: outputDir)
            emitCoreEvents(onOutput: onOutput)
            try writeCoreGeneration(
                to: directory,
                snapshotID: flagValue("--snapshot-id", in: command),
                includeLibraryInsights: false
            )
            return 0
        }
        XCTAssertThrowsError(try service.runPipeline(input: input, dataDir: dataDir, runner: runner)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed for missing library tables, got \(error)")
            }
        }
    }

    func testFailedRequiredMalformedSiblingAndCancellationPreservePreviousPointer() throws {
        let repo = try makeFakeRepo()
        let inputA = try makeTempDirectory("input-a")
        let inputB = try makeTempDirectory("input-b")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: inputA)
            try? FileManager.default.removeItem(at: inputB)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)
        let pointerURL = dataDir.appendingPathComponent("current.json")

        let initialDashboard = try service.runPipeline(
            input: inputA,
            dataDir: dataDir,
            runner: MockImportRunner(handler: coreImportHandler())
        )
        try assertPublishedGeneration(initialDashboard, in: dataDir, matching: inputA)
        let initialPointer = try Data(contentsOf: pointerURL)

        // Structured pipeline error preserves the previous pointer and removes the generation.
        let failRunner = MockImportRunner(handler: coreImportHandler(songsFailed: true, exitCode: 3))
        XCTAssertThrowsError(try service.runPipeline(input: inputB, dataDir: dataDir, runner: failRunner)) { error in
            guard case .pipelineError(let structured) = error as? ImportFailure else {
                return XCTFail("Expected pipelineError, got \(error)")
            }
            XCTAssertEqual(structured.code, "songs_failed")
            XCTAssertEqual(structured.stage, "songs")
            XCTAssertEqual(structured.phase, .read)
        }
        XCTAssertEqual(try Data(contentsOf: pointerURL), initialPointer)
        XCTAssertEqual(generationDirectories(in: dataDir).count, 1)
        try assertPublishedGeneration(initialDashboard, in: dataDir, matching: inputA)

        // Malformed required songs report fails publication.
        let malformedSongsRunner = MockImportRunner(handler: coreImportHandler(malformedSongs: true))
        XCTAssertThrowsError(try service.runPipeline(input: inputB, dataDir: dataDir, runner: malformedSongsRunner)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: pointerURL), initialPointer)
        XCTAssertEqual(generationDirectories(in: dataDir).count, 1)

        // Cancellation preserves the pointer and cleans up the uncommitted generation.
        let cancelRunner = MockImportRunner()
        cancelRunner.handler = { _, _ in
            cancelRunner.cancel()
            return 143
        }
        XCTAssertThrowsError(try service.runPipeline(input: inputB, dataDir: dataDir, runner: cancelRunner)) { error in
            XCTAssertEqual(error as? ImportFailure, .cancelled)
        }
        XCTAssertEqual(try Data(contentsOf: pointerURL), initialPointer)
        XCTAssertEqual(generationDirectories(in: dataDir).count, 1)

        try assertPublishedGeneration(initialDashboard, in: dataDir, matching: inputA)
    }

    func testRunPipelineStopsOnRequiredFailureWithDetails() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)
        // Non-JSON diagnostic lines still map to commandFailed details.
        let runner = MockImportRunner { _, onOutput in
            onOutput("synthetic pipeline error line")
            return 7
        }
        XCTAssertThrowsError(try service.runPipeline(
            input: input,
            dataDir: dataDir,
            runner: runner
        )) { error in
            guard case .commandFailed(let stepID, let title, let exitCode, let output) = error as? ImportFailure else {
                return XCTFail("Expected commandFailed, got \(error)")
            }
            XCTAssertEqual(stepID, "import")
            XCTAssertEqual(title, "Import listening history")
            XCTAssertEqual(exitCode, 7)
            XCTAssertTrue(output.contains("synthetic pipeline error line"))
        }
        XCTAssertEqual(runner.invocations.map(\.command.id), ["import"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataDir.appendingPathComponent("current.json").path))
        XCTAssertTrue(generationDirectories(in: dataDir).isEmpty)
    }

    func testRunPipelineValidationFailureForMissingOrInvalidDashboard() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)
        let runner = MockImportRunner { _, _ in 0 }
        XCTAssertThrowsError(try service.runPipeline(input: input, dataDir: dataDir, runner: runner)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }

        let invalidRunner = MockImportRunner(handler: coreImportHandler(databaseSchemaVersion: "1"))
        XCTAssertThrowsError(try service.runPipeline(input: input, dataDir: dataDir, runner: invalidRunner)) { error in
            guard case .validationFailed(let details) = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
            XCTAssertFalse(details.isEmpty)
        }

    }

    func testRunPipelineCancellationAndMissingExport() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)

        let preCancelled = MockImportRunner { _, _ in 0 }
        preCancelled.cancel()
        XCTAssertThrowsError(try service.runPipeline(input: input, dataDir: dataDir, runner: preCancelled)) { error in
            XCTAssertEqual(error as? ImportFailure, .cancelled)
        }
        XCTAssertTrue(preCancelled.invocations.isEmpty)

        let runner = MockImportRunner()
        runner.handler = { _, _ in
            runner.cancel()
            return 143
        }
        XCTAssertThrowsError(try service.runPipeline(input: input, dataDir: dataDir, runner: runner)) { error in
            XCTAssertEqual(error as? ImportFailure, .cancelled)
        }
        XCTAssertEqual(runner.invocations.map(\.command.id), ["import"])

        let missing = input.appendingPathComponent("does-not-exist")
        XCTAssertThrowsError(try service.runPipeline(input: missing, dataDir: dataDir, runner: MockImportRunner())) { error in
            guard case .missingExport = error as? ImportFailure else {
                return XCTFail("Expected missingExport, got \(error)")
            }
        }
    }

    func testProcessImportRunnerCancelsEntireProcessGroupPromptly() throws {
        let started = expectation(description: "process group started")
        let finished = expectation(description: "runner exits after group SIGTERM")
        let result = LockedBox<Result<Int32, Error>?>(nil)
        let runner = ProcessImportRunner(terminationGraceSeconds: 0.2)
        let command = ImportCommand(
            id: "process-group",
            title: "Process group",
            executable: "/bin/sh",
            arguments: ["-c", "sleep 30 & echo ready; wait"],
            isOptional: false
        )
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let code = try runner.run(command, environment: ["PATH": "/usr/bin:/bin"]) { line in
                    if line == "ready" { started.fulfill() }
                }
                result.withValue { $0 = .success(code) }
            } catch {
                result.withValue { $0 = .failure(error) }
            }
            finished.fulfill()
        }
        wait(for: [started], timeout: 5.0)
        runner.cancel()
        wait(for: [finished], timeout: 5.0)
        guard case .failure(let error)? = result.current else {
            return XCTFail("Expected cancellation failure, got \(String(describing: result.current))")
        }
        XCTAssertEqual(error as? ImportFailure, .cancelled)
    }

    func testProcessImportRunnerSeparatesStderrFromJSONLStdout() throws {
        let runner = ProcessImportRunner(terminationGraceSeconds: 0.2)
        let lines = LockedBox<[String]>([])
        let script = "printf '{\"v\":1,\"type\":\"log\",\"tsMs\":1,\"message\":\"syn'; printf 'synthetic duckdb warning\\n' >&2; printf 'thetic\"}\\n'"
        let command = ImportCommand(
            id: "stderr-separation",
            title: "Stderr separation",
            executable: "/bin/sh",
            arguments: ["-c", script],
            isOptional: false
        )
        let code = try runner.run(command, environment: ["PATH": "/usr/bin:/bin"]) { line in
            lines.withValue { $0.append(line) }
        }
        XCTAssertEqual(code, 0)
        let captured = lines.current
        XCTAssertTrue(
            captured.contains(#"{"v":1,"type":"log","tsMs":1,"message":"synthetic"}"#),
            "Expected intact JSONL frame on stdout, got \(captured)"
        )
        XCTAssertTrue(
            captured.contains("synthetic duckdb warning"),
            "Expected stderr line to remain available for diagnostics, got \(captured)"
        )
    }
}


final class SnapshotPreparerTests: XCTestCase {
    private func makeEnvironment() -> [String: String] {
        ["PATH": "/usr/bin:/bin"]
    }

    func testFastPathUsesExistingDashboardWithoutRunningPipeline() throws {
        let repo = try makeFakeRepo()
        let root = try makeTempDirectory("prep")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: root)
        }
        let export = try makeFakeExport(in: root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let service = try makeService(repo: repo)
        let existing = try service.runPipeline(
            input: export,
            dataDir: dataDir,
            runner: MockImportRunner(handler: dashboardWritingHandler())
        )
        try assertPublishedGeneration(existing, in: dataDir, matching: export)

        let counter = LockedBox(0)
        let runner = MockImportRunner(handler: dashboardWritingHandler())
        let factory: @Sendable () -> any ImportProcessRunning = {
            counter.withValue { $0 += 1 }
            return runner
        }
        let options = LaunchOptions(args: ["app", "--input", export.path, "--data-dir", dataDir.path])
        let result = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: factory
        )
        XCTAssertEqual(result.path, existing.standardizedFileURL.path)
        XCTAssertEqual(counter.current, 0)
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testMissingDashboardRunsPipelineWritesDataDirAndValidates() throws {
        let repo = try makeFakeRepo()
        let root = try makeTempDirectory("prep")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: root)
        }
        let export = try makeFakeExport(in: root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let counter = LockedBox(0)
        let runner = MockImportRunner(handler: dashboardWritingHandler())
        let factory: @Sendable () -> any ImportProcessRunning = {
            counter.withValue { $0 += 1 }
            return runner
        }
        let options = LaunchOptions(args: [
            "app", "--input", export.path, "--data-dir", dataDir.path
        ])
        let result = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: factory
        )
        try assertPublishedGeneration(result, in: dataDir, matching: export)
        let generationDir = result.deletingLastPathComponent()
        XCTAssertEqual(counter.current, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.path))
        XCTAssertEqual(result.lastPathComponent, "listening.duckdb")
        XCTAssertFalse(FileManager.default.fileExists(atPath: generationDir.appendingPathComponent("discovery.json").path))
        XCTAssertEqual(runner.invocations.map(\.command.id), ["import"])
        let importCommand = try XCTUnwrap(runner.invocations.last?.command)
        XCTAssertEqual(
            flagValue("--artwork-dir", in: importCommand),
            dataDir.appendingPathComponent("artwork", isDirectory: true).standardizedFileURL.path
        )
        XCTAssertEqual(
            flagValue("--output-dir", in: importCommand),
            generationDir.standardizedFileURL.path
        )
        XCTAssertEqual(flagValue("--progress-jsonl", in: importCommand), "-")
    }

    func testGenerateForcesPipelineEvenWhenDashboardExists() throws {
        let repo = try makeFakeRepo()
        let root = try makeTempDirectory("prep")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: root)
        }
        let export = try makeFakeExport(in: root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let service = try makeService(repo: repo)
        let existing = try service.runPipeline(
            input: export,
            dataDir: dataDir,
            runner: MockImportRunner(handler: dashboardWritingHandler())
        )

        let runner = MockImportRunner(handler: dashboardWritingHandler())
        let options = LaunchOptions(args: [
            "app", "--input", export.path, "--data-dir", dataDir.path, "--generate"
        ])
        let result = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: { runner }
        )
        try assertPublishedGeneration(result, in: dataDir, matching: export)
        XCTAssertNotEqual(result.path, existing.standardizedFileURL.path)
        XCTAssertFalse(runner.invocations.isEmpty)
    }

    func testNoGenerateNeverRunsPipeline() throws {
        let repo = try makeFakeRepo()
        let root = try makeTempDirectory("prep")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: root)
        }
        let export = try makeFakeExport(in: root)
        let otherRoot = root.appendingPathComponent("other", isDirectory: true)
        let otherExport = try makeFakeExport(in: otherRoot)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let counter = LockedBox(0)
        let factory: @Sendable () -> any ImportProcessRunning = {
            counter.withValue { $0 += 1 }
            return MockImportRunner()
        }

        // Explicit input with --no-generate and no current pointer must throw.
        XCTAssertThrowsError(try SnapshotPreparer.resolveSnapshotPath(
            options: LaunchOptions(args: ["app", "--input", export.path, "--data-dir", dataDir.path, "--no-generate"]),
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: factory
        )) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        XCTAssertEqual(counter.current, 0)

        // Matching source succeeds; mismatched source throws without running pipeline.
        let service = try makeService(repo: repo)
        let published = try service.runPipeline(
            input: export,
            dataDir: dataDir,
            runner: MockImportRunner(handler: dashboardWritingHandler())
        )
        let matched = try SnapshotPreparer.resolveSnapshotPath(
            options: LaunchOptions(args: ["app", "--input", export.path, "--data-dir", dataDir.path, "--no-generate"]),
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: factory
        )
        XCTAssertEqual(matched.path, published.standardizedFileURL.path)
        XCTAssertEqual(counter.current, 0)

        XCTAssertThrowsError(try SnapshotPreparer.resolveSnapshotPath(
            options: LaunchOptions(args: ["app", "--input", otherExport.path, "--data-dir", dataDir.path, "--no-generate"]),
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: factory
        )) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }
        XCTAssertEqual(counter.current, 0)
    }

    func testRelativeInputAndDataDirResolveAgainstCwdAndRepoRoot() throws {
        let repo = try makeFakeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let export = try makeFakeExport(in: repo)
        let movedExport = export
        let temp = repo.appendingPathComponent("temp", isDirectory: true)
        try FileManager.default.moveItem(at: movedExport, to: temp)
        let cwd = repo.appendingPathComponent("macos", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)

        let runner = MockImportRunner(handler: dashboardWritingHandler())
        let options = LaunchOptions(args: ["app", "--input", "temp", "--data-dir", "local/out"])
        let result = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: cwd,
            fallbackDirectories: [],
            runnerFactory: { runner }
        )
        try assertPublishedGeneration(result, in: repo.appendingPathComponent("local/out"), matching: temp)
        let dashboard = try XCTUnwrap(runner.invocations.first { $0.command.id == "import" })
        let inputArg = try XCTUnwrap(dashboard.command.arguments.firstIndex(of: "--input")).advanced(by: 1)
        XCTAssertEqual(dashboard.command.arguments[inputArg], temp.standardizedFileURL.path)
    }

    func testImportOnlyForcesPipelineAndMissingInputRejected() throws {
        let repo = try makeFakeRepo()
        let root = try makeTempDirectory("prep")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: root)
        }
        let export = try makeFakeExport(in: root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let service = try makeService(repo: repo)
        let existing = try service.runPipeline(
            input: export,
            dataDir: dataDir,
            runner: MockImportRunner(handler: dashboardWritingHandler())
        )
        let runner = MockImportRunner(handler: dashboardWritingHandler())
        let options = LaunchOptions(args: [
            "app", "--input", export.path, "--data-dir", dataDir.path, "--import-only"
        ])
        let result = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: { runner }
        )
        XCTAssertFalse(runner.invocations.isEmpty)
        XCTAssertNotEqual(result.path, existing.standardizedFileURL.path)
        try assertPublishedGeneration(result, in: dataDir, matching: export)

        let emptyFolder = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
        let emptyDataDir = root.appendingPathComponent("empty-data", isDirectory: true)
        let badOptions = LaunchOptions(args: ["app", "--input", emptyFolder.path, "--data-dir", emptyDataDir.path])
        XCTAssertThrowsError(try SnapshotPreparer.resolveSnapshotPath(
            options: badOptions,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: { MockImportRunner() }
        )) { error in
            guard case .invalidExport = error as? ImportFailure else {
                return XCTFail("Expected invalidExport, got \(error)")
            }
        }
    }

    func testSwitchingExportsKeepsPinnedRecentIdentity() throws {
        let repo = try makeFakeRepo()
        let root = try makeTempDirectory("prep-ab")
        let suite = "SnapshotPreparerAB-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: root)
        }
        let parentA = root.appendingPathComponent("sourceA", isDirectory: true)
        let parentB = root.appendingPathComponent("sourceB", isDirectory: true)
        let exportA = try makeFakeExport(in: parentA)
        let exportB = try makeFakeExport(in: parentB)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let store = RecentSourcesStore(defaults: defaults)

        let dashA = try SnapshotPreparer.resolveSnapshotPath(
            options: LaunchOptions(args: ["app", "--input", exportA.path, "--data-dir", dataDir.path]),
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: { MockImportRunner(handler: dashboardWritingHandler()) }
        )
        let genA = dashA.deletingLastPathComponent()
        try assertPublishedGeneration(dashA, in: dataDir, matching: exportA)
        store.add(path: exportA.path, kind: .exportFolder, dataDir: genA.path)

        let dashB = try SnapshotPreparer.resolveSnapshotPath(
            options: LaunchOptions(args: ["app", "--input", exportB.path, "--data-dir", dataDir.path]),
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: { MockImportRunner(handler: dashboardWritingHandler()) }
        )
        let genB = dashB.deletingLastPathComponent()
        try assertPublishedGeneration(dashB, in: dataDir, matching: exportB)
        store.add(path: exportB.path, kind: .exportFolder, dataDir: genB.path)

        XCTAssertNotEqual(genA.path, genB.path)
        XCTAssertEqual(try SnapshotGeneration.current(in: dataDir).standardizedFileURL.path, dashB.standardizedFileURL.path)
        XCTAssertThrowsError(try SnapshotGeneration.current(in: dataDir, matching: exportA)) { error in
            guard case .validationFailed = error as? ImportFailure else {
                return XCTFail("Expected validationFailed, got \(error)")
            }
        }

        let loaded = store.load()
        XCTAssertEqual(loaded.count, 2)
        let recentB = loaded[0]
        let recentA = loaded[1]
        XCTAssertEqual(recentA.path, exportA.path)
        XCTAssertEqual(recentA.dataDir, genA.path)
        XCTAssertEqual(recentB.path, exportB.path)
        XCTAssertEqual(recentB.dataDir, genB.path)

        // Each pinned recent generation remains valid only for its own source identity.
        XCTAssertEqual(
            try SnapshotGeneration.checkedDashboard(in: genA, matching: exportA).standardizedFileURL.path,
            dashA.standardizedFileURL.path
        )
        XCTAssertEqual(
            try SnapshotGeneration.checkedDashboard(in: genB, matching: exportB).standardizedFileURL.path,
            dashB.standardizedFileURL.path
        )
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: genA, matching: exportB))
        XCTAssertThrowsError(try SnapshotGeneration.checkedDashboard(in: genB, matching: exportA))
    }
}


final class RecentSourcesStoreTests: XCTestCase {
    func testAddDedupeLimitFilterMissingAndClear() throws {
        let suite = "RecentSourcesStoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentSourcesStore(defaults: defaults)
        let root = try makeTempDirectory("recent")
        defer { try? FileManager.default.removeItem(at: root) }

        var paths: [URL] = []
        for index in 0..<10 {
            let url = root.appendingPathComponent("source-\(index)")
            try Data("x".utf8).write(to: url)
            paths.append(url)
            store.add(path: url.path, kind: .exportFolder, dataDir: "/tmp/data-\(index)", date: Date(timeIntervalSince1970: Double(index)))
        }
        var loaded = store.load()
        XCTAssertEqual(loaded.count, RecentSourcesStore.maxCount)
        XCTAssertEqual(loaded.first?.path, paths[9].path)

        // Re-adding moves to front without duplicating.
        store.add(path: paths[5].path, kind: .exportFolder, dataDir: "/tmp/data-5", date: Date())
        loaded = store.load()
        XCTAssertEqual(loaded.count, RecentSourcesStore.maxCount)
        XCTAssertEqual(loaded.first?.path, paths[5].path)
        XCTAssertEqual(Set(loaded.map(\.path)).count, loaded.count)

        // Missing files are filtered from loads.
        try FileManager.default.removeItem(at: paths[5])
        XCTAssertFalse(store.load().contains(where: { $0.path == paths[5].path }))

        // Snapshot and folder kinds are distinct entries.
        store.add(path: paths[9].path, kind: .snapshot, dataDir: nil)
        XCTAssertEqual(store.load().first?.kind, .snapshot)
        XCTAssertEqual(store.load().filter { $0.path == paths[9].path }.count, 2)

        store.clear()
        XCTAssertTrue(store.load().isEmpty)
    }
}


@MainActor
final class WelcomeImportViewTests: XCTestCase {
    override func setUp() async throws {
        _ = NSApplication.shared
    }

    func testWelcomeRoutesDroppedDatabaseToSnapshotPickerCallback() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).duckdb")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let view = WelcomeView()
        var received: URL?
        view.onDropSnapshot = { received = $0 }
        XCTAssertTrue(view.acceptDroppedURLs([url]))
        XCTAssertEqual(received, url)
    }

    func testWelcomeDropZoneOpensPickerOnlyWhenAvailable() {
        let view = WelcomeView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        var requests = 0
        view.onImportFolder = { requests += 1 }
        XCTAssertTrue(view.dropZone.accessibilityPerformPress())
        XCTAssertEqual(requests, 1)
        view.setState(.working("Opening"))
        _ = view.dropZone.accessibilityPerformPress()
        XCTAssertEqual(requests, 1)
    }

    func testImportViewStateTransitionsAndCallbacks() throws {
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        let steps = [
            ImportView.Step(id: "dashboard", title: "Dashboard + days", isOptional: false),
            ImportView.Step(id: "replay", title: "Replay archive", isOptional: false),
            ImportView.Step(id: "discovery", title: "Discovery (optional)", isOptional: true)
        ]
        view.configure(steps: steps, inputPath: "/tmp/export", dataDir: "/tmp/data")
        XCTAssertEqual(view.steps.count, 3)
        XCTAssertEqual(view.state, .idle)
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertTrue(view.openDashboardButton.isHidden)

        view.setStep(ImportProgress(index: 0, total: 3, stepID: "dashboard", stepTitle: "Dashboard + days", isOptional: false))
        XCTAssertFalse(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertTrue(view.progressIndicator.isHidden == false)
        XCTAssertFalse(view.stepperView.isHidden)

        view.setStep(ImportProgress(index: 1, total: 3, stepID: "replay", stepTitle: "Replay archive", isOptional: false))

        view.apply(.failed(message: "The Replay archive step failed.", details: "Step: Replay archive (replay)\nExit status: 2"))
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertFalse(view.retryButton.isHidden)
        XCTAssertFalse(view.errorBox.isHidden)
        XCTAssertEqual(view.errorLabel.stringValue, "The Replay archive step failed.")
        XCTAssertTrue(view.errorDetailsLabel.stringValue.contains("Exit status: 2"))

        var events: [String] = []
        view.onRetry = { events.append("retry") }
        view.retryButton.performClick(nil)
        XCTAssertEqual(events, ["retry"])

        view.apply(.cancelled)
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertFalse(view.chooseFolderButton.isHidden)
        XCTAssertFalse(view.backToWelcomeButton.isHidden)

        view.apply(.succeeded(dataDir: "/tmp/data"))
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertFalse(view.openDashboardButton.isHidden)
        XCTAssertTrue(view.heroView.isHidden, "Solo Ready screen hides the import animation")
        XCTAssertTrue(view.stepperView.isHidden, "Solo Ready screen hides the bottom stepper")
        view.onOpenDashboard = { events.append("dashboard") }
        view.openDashboardButton.performClick(nil)
        XCTAssertEqual(events, ["retry", "dashboard"])
    }

    func testReadyRequestsDashboardOnceWithoutWaitingForExitAnimation() {
        let view = configuredImportView()
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.reduceMotionOverride = false
        view.apply(.succeeded(dataDir: "/tmp/data"))
        window.orderFront(nil)
        var requests = 0
        view.onOpenDashboard = { requests += 1 }
        view.openDashboardButton.performClick(nil)
        view.openDashboardButton.performClick(nil)
        XCTAssertEqual(requests, 1)
    }

    func testImportGlassButtonsSizeAndReceiveHitTests() {
        _ = NSApplication.shared
        let view = configuredImportView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        view.apply(.succeeded(dataDir: "/tmp/data"))
        view.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(view.openDashboardButton.bounds.height, 30)
        XCTAssertGreaterThan(view.openDashboardButton.bounds.width, 200)
        let heroCenter = view.convert(
            NSPoint(x: view.openDashboardButton.bounds.midX, y: view.openDashboardButton.bounds.midY),
            from: view.openDashboardButton
        )
        let heroHit = view.hitTest(heroCenter)
        XCTAssertNotNil(heroHit)
        XCTAssertTrue(
            heroHit?.isDescendant(of: view.openDashboardButton) == true,
            "Expected hit test at Explore history center to land inside openDashboardButton, got \(String(describing: heroHit))"
        )

        view.apply(.failed(message: "Failed", details: ""))
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.retryButton.bounds.height, 20)
        let retryCenter = view.convert(
            NSPoint(x: view.retryButton.bounds.midX, y: view.retryButton.bounds.midY),
            from: view.retryButton
        )
        let retryHit = view.hitTest(retryCenter)
        XCTAssertNotNil(retryHit)
        XCTAssertTrue(retryHit?.isDescendant(of: view.retryButton) == true)
    }

    private func configuredImportView() -> ImportView {
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        view.configure(
            steps: [
                ImportView.Step(id: "dashboard", title: "Dashboard + days", isOptional: false),
                ImportView.Step(id: "replay", title: "Replay archive", isOptional: false),
                ImportView.Step(id: "discovery", title: "Discovery (optional)", isOptional: true)
            ],
            inputPath: "/tmp/export",
            dataDir: "/tmp/data"
        )
        return view
    }

    func testImportViewGatesReadyUntilPublicationSucceeds() throws {
        let view = configuredImportView()
        view.gatesReadyOnPublication = true
        let summary = ImportSummary(
            totalMilliseconds: 60_000,
            totalHours: 12,
            distinctArtists: 3,
            distinctSongs: 4,
            distinctDays: 2,
            startDate: "2024-03-01",
            endDate: "2024-03-15",
            cacheHits: 0,
            skippedStages: [],
        )
        view.apply(.running(stepIndex: 0, total: 1, stepTitle: "Import listening history"))
        view.apply(event: .phase(
            tsMs: 10, phase: .ready, status: .active,
            headline: "Your history is ready", detail: "All views ready"
        ))
        view.apply(event: .complete(tsMs: 20, summary: summary))

        XCTAssertEqual(view.state, .running(stepIndex: 0, total: 1, stepTitle: "Import listening history"))
        XCTAssertEqual(view.currentPhase, .build)
        XCTAssertEqual(view.lastSummary, summary)
        XCTAssertTrue(view.openDashboardButton.isHidden)
        XCTAssertNotEqual(view.titleLabel.stringValue, "Your history is ready")
        XCTAssertTrue(view.summaryStack.isHidden)

        view.apply(.succeeded(dataDir: "/tmp/data"))
        XCTAssertEqual(view.state, .succeeded(dataDir: "/tmp/data"))
        XCTAssertEqual(view.currentPhase, .ready)
        XCTAssertFalse(view.openDashboardButton.isHidden)
        XCTAssertEqual(view.titleLabel.stringValue, "Your history is ready")
        XCTAssertFalse(view.summaryStack.isHidden)
    }

    func testImportViewDirectCompleteStillTransitionsWhenNotGated() throws {
        let view = configuredImportView()
        let summary = ImportSummary(
            totalMilliseconds: 60_000,
            totalHours: 12,
            distinctArtists: 3,
            distinctSongs: 4,
            distinctDays: 2,
            startDate: "2024-03-01",
            endDate: "2024-03-15",
            cacheHits: 0,
            skippedStages: [],
        )
        view.apply(.running(stepIndex: 0, total: 1, stepTitle: "Import listening history"))
        view.apply(event: .complete(tsMs: 20, summary: summary))
        XCTAssertEqual(view.state, .succeeded(dataDir: "/tmp/data"))
        XCTAssertFalse(view.openDashboardButton.isHidden)
        XCTAssertFalse(view.summaryStack.isHidden)
    }

    func testImportViewErrorDetailsDisclosureCollapsesLongDetails() throws {
        let view = configuredImportView()
        let longDetails = "Step: Import listening history (import)\nExit status: 2\nline one\nline two"
        view.apply(.failed(message: "Import failed.", details: longDetails))
        XCTAssertEqual(view.errorDetailsLabel.stringValue, longDetails)
        XCTAssertTrue(view.errorDetailsLabel.isHidden, "Multiline details should be collapsed by default")
        let toggle = try XCTUnwrap(findButton(in: view, title: "Show details"))
        toggle.performClick(nil)
        XCTAssertFalse(view.errorDetailsLabel.isHidden)
        toggle.performClick(nil)
        XCTAssertTrue(view.errorDetailsLabel.isHidden)

        view.apply(.failed(message: "Import failed.", details: "exit 1"))
        XCTAssertFalse(view.errorDetailsLabel.isHidden, "Short single-line details should stay visible")
        XCTAssertTrue(findButton(in: view, title: "Show details")?.isHidden ?? true)
        XCTAssertNil(findButton(in: view, title: "Hide details"))
    }

    func testImportFailedAndCancelledOfferRecoveryActionsAndCallbacks() throws {
        _ = NSApplication.shared
        let view = configuredImportView()
        var events: [String] = []
        view.onRetry = { events.append("retry") }
        view.onChooseAnotherFolder = { events.append("choose") }
        view.onBackToWelcome = { events.append("welcome") }

        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)

        view.setStep(ImportProgress(index: 0, total: 3, stepID: "dashboard", stepTitle: "Dashboard + days", isOptional: false))
        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)

        view.apply(.failed(message: "Import failed.", details: "exit 1"))
        XCTAssertFalse(view.retryButton.isHidden)
        XCTAssertFalse(view.chooseFolderButton.isHidden)
        XCTAssertFalse(view.backToWelcomeButton.isHidden)
        view.retryButton.performClick(nil)
        view.chooseFolderButton.performClick(nil)
        view.backToWelcomeButton.performClick(nil)
        XCTAssertEqual(events, ["retry", "choose", "welcome"])

        events.removeAll()
        view.apply(.cancelled)
        XCTAssertTrue(view.retryButton.isHidden, "Cancelled imports should not offer Retry Import")
        XCTAssertFalse(view.chooseFolderButton.isHidden)
        XCTAssertFalse(view.backToWelcomeButton.isHidden)
        view.chooseFolderButton.performClick(nil)
        view.backToWelcomeButton.performClick(nil)
        XCTAssertEqual(events, ["choose", "welcome"])

        view.apply(.succeeded(dataDir: "/tmp/data"))
        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)
        XCTAssertFalse(view.openDashboardButton.isHidden)
    }

    func testImportViewVisibilityMatrixPinsReturnAndRunningButtons() throws {
        let view = configuredImportView()

        // Idle (from configure): every action button and the error box stay hidden.
        XCTAssertTrue(view.errorBox.isHidden)
        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)
        XCTAssertTrue(view.returnToDashboardButton.isHidden)
        XCTAssertTrue(view.openDashboardButton.isHidden)

        view.setHasExistingDashboard(true)

        // A running phase event shows only Cancel (enabled).
        view.apply(event: .phase(
            tsMs: 10, phase: .read, status: .active,
            headline: "Reading listening history", detail: "Scanning"
        ))
        XCTAssertFalse(view.cancelButton.isHidden)
        XCTAssertTrue(view.cancelButton.isEnabled)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertTrue(view.chooseFolderButton.isHidden)
        XCTAssertTrue(view.backToWelcomeButton.isHidden)
        XCTAssertTrue(view.returnToDashboardButton.isHidden)
        XCTAssertTrue(view.openDashboardButton.isHidden)
        XCTAssertTrue(view.errorBox.isHidden)

        // Failed offers Return to Dashboard because one exists.
        view.apply(.failed(message: "Import failed.", details: "exit 1"))
        XCTAssertFalse(view.returnToDashboardButton.isHidden)
        XCTAssertFalse(view.errorBox.isHidden)

        // Cancelled offers it too, still without Retry.
        view.apply(.cancelled)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertFalse(view.returnToDashboardButton.isHidden)
        XCTAssertTrue(view.errorBox.isHidden)

        // The gated finalizing state shows only Cancel again.
        view.gatesReadyOnPublication = true
        view.apply(.running(stepIndex: 0, total: 1, stepTitle: "Import listening history"))
        view.apply(event: .phase(
            tsMs: 20, phase: .ready, status: .active,
            headline: "Your history is ready", detail: "All views ready"
        ))
        XCTAssertFalse(view.cancelButton.isHidden)
        XCTAssertTrue(view.cancelButton.isEnabled)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertTrue(view.returnToDashboardButton.isHidden)
        XCTAssertTrue(view.openDashboardButton.isHidden)
        XCTAssertTrue(view.errorBox.isHidden)

        // Succeeded hides Return again and shows only Explore history.
        view.apply(.succeeded(dataDir: "/tmp/data"))
        XCTAssertTrue(view.returnToDashboardButton.isHidden)
        XCTAssertFalse(view.openDashboardButton.isHidden)
    }

}
