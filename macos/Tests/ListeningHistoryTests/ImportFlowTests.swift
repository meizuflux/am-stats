import AppKit
import XCTest
@testable import ListeningHistory

// MARK: - Test support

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
    try FileManager.default.createDirectory(at: root.appendingPathComponent("analysis"), withIntermediateDirectories: true)
    try Data("".utf8).write(to: root.appendingPathComponent("analysis/dashboard.py"))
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

private func outputPath(in command: ImportCommand) -> String? {
    guard let index = command.arguments.firstIndex(of: "--output"), index + 1 < command.arguments.count else {
        return nil
    }
    return command.arguments[index + 1]
}

private func dashboardWritingHandler() -> @Sendable (ImportCommand, @escaping @Sendable (String) -> Void) throws -> Int32 {
    let fixture = fixtureURL()
    return { command, onOutput in
        onOutput("aggregate output for \(command.id)")
        if command.id == "dashboard", let destination = outputPath(in: command) {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination) { try fm.removeItem(atPath: destination) }
            try fm.copyItem(at: fixture, to: URL(fileURLWithPath: destination))
        }
        return 0
    }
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

// MARK: - LaunchOptions tests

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
        XCTAssertFalse(options.skipDiscovery)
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
            "--skip-discovery",
            "--import-only"
        ])
        XCTAssertNil(options.parseError)
        XCTAssertTrue(options.verify)
        XCTAssertEqual(options.inputPath, "temp")
        XCTAssertEqual(options.dataDir, "local/out")
        XCTAssertEqual(options.captureDir, "/tmp/caps")
        XCTAssertTrue(options.generate)
        XCTAssertFalse(options.noGenerate)
        XCTAssertTrue(options.skipDiscovery)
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

// MARK: - Runner and repo resolution tests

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

        let export = try makeFakeExport(in: root)
        XCTAssertTrue(ExportFolderInspector.looksLikeAppleMusicExport(export))
        XCTAssertFalse(ExportFolderInspector.looksLikeAppleMusicExport(export.appendingPathComponent("Apple Music Activity/Apple Music Play Activity.csv")))

        let incomplete = root.appendingPathComponent("incomplete/Apple Music Activity", isDirectory: true)
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
        try Data("".utf8).write(to: incomplete.appendingPathComponent("Apple Music Play Activity.csv"))
        XCTAssertFalse(ExportFolderInspector.looksLikeAppleMusicExport(root.appendingPathComponent("incomplete")))
    }
}

// MARK: - ImportService pipeline tests

final class ImportServiceTests: XCTestCase {
    func testCommandPlanUsesExplicitOfflineSafeArguments() throws {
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

        XCTAssertEqual(commands.map(\.id), ["dashboard", "replay", "insights", "statistics", "songs", "song_behavior", "eras", "discovery"])
        XCTAssertEqual(commands.map(\.isOptional), [false, false, false, false, false, false, false, true])

        let python = repo.appendingPathComponent("analysis/.venv/bin/python").path
        let analysis = repo.appendingPathComponent("analysis").path
        let inputPath = input.standardizedFileURL.path
        let dataPath = dataDir.standardizedFileURL.path

        XCTAssertEqual(commands[0].executable, python)
        XCTAssertEqual(commands[0].arguments, [
            "\(analysis)/dashboard.py",
            "--input", inputPath,
            "--output", "\(dataPath)/dashboard.json",
            "--days-output", "\(dataPath)/days.json"
        ])
        XCTAssertEqual(commands[1].arguments, [
            "\(analysis)/replay.py", "--input", inputPath, "--output", "\(dataPath)/replay.json"
        ])
        XCTAssertEqual(commands[2].arguments, [
            "\(analysis)/insights.py", "--input", "\(dataPath)/replay.json", "--output", "\(dataPath)/insights.json"
        ])
        XCTAssertEqual(commands[3].arguments, [
            "\(analysis)/statistics_export.py", "--input", inputPath, "--output", "\(dataPath)/statistics.json", "--weekdays"
        ])
        XCTAssertEqual(commands[4].arguments, [
            "\(analysis)/song_explorer.py", "--input", inputPath, "--output", "\(dataPath)/songs.json"
        ])
        XCTAssertEqual(commands[5].arguments, [
            "\(analysis)/song_behavior.py", "--input", inputPath, "--output", "\(dataPath)/song_behavior.json"
        ])
        XCTAssertEqual(commands[6].arguments, [
            "\(analysis)/eras.py", "--input", inputPath, "--output-prefix", "\(dataPath)/eras"
        ])
        XCTAssertEqual(commands[7].arguments, [
            "\(analysis)/discovery.py", "--input", inputPath, "--output", "\(dataPath)/discovery.json"
        ])

        let withoutDiscovery = service.commands(input: input, dataDir: dataDir, skipDiscovery: true)
        XCTAssertEqual(withoutDiscovery.map(\.id), ["dashboard", "replay", "insights", "statistics", "songs", "song_behavior", "eras"])
    }

    func testUVCommandAddsMLOnlyForDiscoveryAndEnvironmentIsOffline() throws {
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
        XCTAssertEqual(Array(commands[0].arguments.prefix(5)), [
            "run", "--project", analysis, "python", "\(analysis)/dashboard.py"
        ])
        XCTAssertEqual(commands[0].executable, uv.path)
        XCTAssertFalse(commands[0].arguments.contains("--extra"))
        let discovery = try XCTUnwrap(commands.last)
        XCTAssertEqual(Array(discovery.arguments.prefix(7)), [
            "run", "--project", analysis, "--extra", "ml", "python", "\(analysis)/discovery.py"
        ])
        let env = service.processEnvironment
        XCTAssertEqual(env["UV_OFFLINE"], "1")
        XCTAssertTrue(env["PATH"]?.contains("/opt/homebrew/bin") == true)
        XCTAssertTrue(env["PATH"]?.contains("/usr/local/bin") == true)
        XCTAssertTrue(env["PATH"]?.contains("/usr/bin:/bin") == true)
    }

    func testRunPipelineStreamsOutputHandlesOptionalFailureAndValidates() throws {
        let repo = try makeFakeRepo()
        let input = try makeTempDirectory("input")
        let dataDir = try makeTempDirectory("data")
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: dataDir)
        }
        let service = try makeService(repo: repo)
        let writeHandler = dashboardWritingHandler()
        let runner = MockImportRunner { command, onOutput in
            if command.id == "discovery" { return 1 }
            return try writeHandler(command, onOutput)
        }
        let outputs = LockedBox<[String]>([])
        let progress = LockedBox<[String]>([])
        let onOutput: @Sendable (String) -> Void = { line in outputs.withValue { $0.append(line) } }
        let onProgress: @Sendable (ImportProgress) -> Void = { item in
            progress.withValue { $0.append("\(item.stepNumber)/\(item.total):\(item.stepID)") }
        }
        let dashboard = try service.runPipeline(
            input: input,
            dataDir: dataDir,
            runner: runner,
            onProgress: onProgress,
            onOutput: onOutput
        )
        XCTAssertEqual(dashboard.path, dataDir.appendingPathComponent("dashboard.json").standardizedFileURL.path)
        XCTAssertEqual(runner.invocations.map(\.command.id), ["dashboard", "replay", "insights", "statistics", "songs", "song_behavior", "eras", "discovery"])
        XCTAssertEqual(progress.current, [
            "1/8:dashboard", "2/8:replay", "3/8:insights", "4/8:statistics",
            "5/8:songs", "6/8:song_behavior", "7/8:eras", "8/8:discovery"
        ])
        XCTAssertTrue(outputs.current.contains("aggregate output for dashboard"))
        XCTAssertTrue(outputs.current.contains(where: { $0.contains("Optional step Discovery (optional) skipped (exit 1)") }))
        XCTAssertEqual(runner.invocations.first?.environment["UV_OFFLINE"], "1")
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
        let writeHandler = dashboardWritingHandler()
        let runner = MockImportRunner { command, onOutput in
            if command.id == "replay" {
                onOutput("replay aggregate error line")
                return 7
            }
            return try writeHandler(command, onOutput)
        }
        XCTAssertThrowsError(try service.runPipeline(
            input: input,
            dataDir: dataDir,
            runner: runner
        )) { error in
            guard case .commandFailed(let stepID, let title, let exitCode, let output) = error as? ImportFailure else {
                return XCTFail("Expected commandFailed, got \(error)")
            }
            XCTAssertEqual(stepID, "replay")
            XCTAssertEqual(title, "Replay archive")
            XCTAssertEqual(exitCode, 7)
            XCTAssertTrue(output.contains("replay aggregate error line"))
        }
        XCTAssertEqual(runner.invocations.map(\.command.id), ["dashboard", "replay"])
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

        let invalidRunner = MockImportRunner { command, _ in
            if command.id == "dashboard", let destination = outputPath(in: command) {
                try Data("{not json".utf8).write(to: URL(fileURLWithPath: destination))
            }
            return 0
        }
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
        runner.handler = { command, _ in
            if command.id == "replay" {
                runner.cancel()
                return 143
            }
            return 0
        }
        XCTAssertThrowsError(try service.runPipeline(input: input, dataDir: dataDir, runner: runner)) { error in
            XCTAssertEqual(error as? ImportFailure, .cancelled)
        }
        XCTAssertEqual(runner.invocations.map(\.command.id), ["dashboard", "replay"])

        let missing = input.appendingPathComponent("does-not-exist")
        XCTAssertThrowsError(try service.runPipeline(input: missing, dataDir: dataDir, runner: MockImportRunner())) { error in
            guard case .missingExport = error as? ImportFailure else {
                return XCTFail("Expected missingExport, got \(error)")
            }
        }
    }
}

// MARK: - SnapshotPreparer tests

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
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let existing = dataDir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: fixtureURL(), to: existing)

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
            "app", "--input", export.path, "--data-dir", dataDir.path, "--skip-discovery"
        ])
        let result = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: factory
        )
        XCTAssertEqual(result.path, dataDir.appendingPathComponent("dashboard.json").standardizedFileURL.path)
        XCTAssertEqual(counter.current, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.path))
        XCTAssertEqual(runner.invocations.map(\.command.id), ["dashboard", "replay", "insights", "statistics", "songs", "song_behavior", "eras"])
        XCTAssertEqual(runner.invocations.first?.command.arguments.contains("--days-output"), true)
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
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtureURL(), to: dataDir.appendingPathComponent("dashboard.json"))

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
        XCTAssertEqual(result.path, dataDir.appendingPathComponent("dashboard.json").standardizedFileURL.path)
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
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let counter = LockedBox(0)
        let factory: @Sendable () -> any ImportProcessRunning = {
            counter.withValue { $0 += 1 }
            return MockImportRunner()
        }
        let options = LaunchOptions(args: [
            "app", "--input", export.path, "--data-dir", dataDir.path, "--no-generate"
        ])
        let result = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: factory
        )
        XCTAssertEqual(result.path, dataDir.appendingPathComponent("dashboard.json").standardizedFileURL.path)
        XCTAssertEqual(counter.current, 0)
        XCTAssertNotNil(SnapshotValidator.errorMessage(for: result))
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
        let expected = repo.appendingPathComponent("local/out/dashboard.json").standardizedFileURL.path
        XCTAssertEqual(result.path, expected)
        let dashboard = try XCTUnwrap(runner.invocations.first)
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
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtureURL(), to: dataDir.appendingPathComponent("dashboard.json"))
        let runner = MockImportRunner(handler: dashboardWritingHandler())
        let options = LaunchOptions(args: [
            "app", "--input", export.path, "--data-dir", dataDir.path, "--import-only"
        ])
        _ = try SnapshotPreparer.resolveSnapshotPath(
            options: options,
            environment: makeEnvironment(),
            cwd: repo,
            fallbackDirectories: [],
            runnerFactory: { runner }
        )
        XCTAssertFalse(runner.invocations.isEmpty)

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
}

// MARK: - Recent sources tests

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

// MARK: - Welcome / Import view tests

@MainActor
final class WelcomeImportViewTests: XCTestCase {
    override func setUp() async throws {
        _ = NSApplication.shared
    }

    func testWelcomeViewActionsStateAndLayout() throws {
        let view = WelcomeView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.importButton.title, "Import Apple Music Export Folder…")
        XCTAssertEqual(view.openSnapshotButton.title, "Open Dashboard Snapshot…")
        XCTAssertEqual(view.existingLocalButton.title, "Use existing analysis/local")
        XCTAssertTrue(view.existingLocalButton.isHidden)
        XCTAssertTrue(view.errorBox.isHidden)
        XCTAssertEqual(view.state, .idle)

        view.setUseExistingLocalAvailable(true)
        XCTAssertFalse(view.existingLocalButton.isHidden)
        view.setUseExistingLocalAvailable(false)
        XCTAssertTrue(view.existingLocalButton.isHidden)

        var events: [String] = []
        view.onImportFolder = { events.append("import") }
        view.onOpenSnapshot = { events.append("snapshot") }
        view.onUseExistingLocal = { events.append("existing") }
        view.importButton.performClick(nil)
        view.openSnapshotButton.performClick(nil)
        view.setUseExistingLocalAvailable(true)
        view.existingLocalButton.performClick(nil)
        XCTAssertEqual(events, ["import", "snapshot", "existing"])

        view.setState(.error("That folder doesn't look like an Apple Music export."))
        XCTAssertFalse(view.errorBox.isHidden)
        XCTAssertEqual(view.errorLabel.stringValue, "That folder doesn't look like an Apple Music export.")
        view.setState(.idle)
        XCTAssertTrue(view.errorBox.isHidden)

        XCTAssertGreaterThan(view.titleLabel.frame.width, 100)
        XCTAssertGreaterThan(view.dropZone.frame.width, 300)
        XCTAssertGreaterThan(view.dropZone.frame.height, 80)
        XCTAssertGreaterThan(view.importButton.frame.width, 100)
        XCTAssertTrue(view.frame.contains(view.dropZone.frame))
    }

    func testWelcomeDragAcceptanceAndRecentRows() throws {
        let view = WelcomeView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        let root = try makeTempDirectory("welcome-drop")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("export", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let snapshot = root.appendingPathComponent("dashboard.json")
        try Data("{}".utf8).write(to: snapshot)
        let text = root.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)

        var droppedFolders: [URL] = []
        var droppedSnapshots: [URL] = []
        view.onDropExportFolder = { droppedFolders.append($0) }
        view.onDropSnapshot = { droppedSnapshots.append($0) }

        XCTAssertTrue(view.acceptDroppedURLs([folder]))
        XCTAssertEqual(droppedFolders, [folder])
        XCTAssertTrue(view.acceptDroppedURLs([snapshot]))
        XCTAssertEqual(droppedSnapshots, [snapshot])
        XCTAssertFalse(view.acceptDroppedURLs([text]))
        if case .error(let message) = view.state {
            XCTAssertTrue(message.contains(".json"))
        } else {
            XCTFail("Expected inline error for unsupported drop type")
        }

        let sources = [
            RecentSource(path: folder.path, kind: .exportFolder, dataDir: "/tmp/out", date: Date()),
            RecentSource(path: snapshot.path, kind: .snapshot, dataDir: nil, date: Date())
        ]
        var opened: [RecentSource] = []
        view.onOpenRecent = { opened.append($0) }
        view.setRecentSources(sources)
        XCTAssertEqual(view.recentRowButtons.count, 2)
        XCTAssertFalse(view.recentStack.isHidden)
        XCTAssertTrue(view.recentEmptyLabel.isHidden)
        view.recentRowButtons[1].performClick(nil)
        XCTAssertEqual(opened.first?.path, snapshot.path)
        XCTAssertEqual(opened.first?.kind, .snapshot)
    }

    func testOnboardingViewsUseFixedDarkColorsRegardlessOfAppearance() throws {
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))

        for color in [OnboardingPalette.errorText, OnboardingPalette.errorBackground,
                      OnboardingPalette.errorBorder, OnboardingPalette.successText,
                      OnboardingPalette.failureText] {
            // Compare resolved RGBA components; CGColor descriptions include
            // ephemeral object addresses and make this assertion flaky.
            func components(_ color: NSColor, in appearance: NSAppearance) -> [CGFloat] {
                var resolved = color
                appearance.performAsCurrentDrawingAppearance {
                    resolved = color.usingColorSpace(.sRGB) ?? color
                }
                return [resolved.redComponent, resolved.greenComponent,
                        resolved.blueComponent, resolved.alphaComponent]
            }
            let lightComponents = components(color, in: light)
            let darkComponents = components(color, in: dark)
            XCTAssertEqual(lightComponents.count, darkComponents.count)
            for (lhs, rhs) in zip(lightComponents, darkComponents) {
                XCTAssertEqual(lhs, rhs, accuracy: 0.0001)
            }
        }
        XCTAssertEqual(OnboardingPalette.errorBackground, NSColor(hex: 0x3B211E))
        XCTAssertEqual(OnboardingPalette.successText, NSColor(hex: 0x6FD69A))

        let welcome = WelcomeView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        welcome.setState(.error("Something went wrong."))
        welcome.appearance = light
        welcome.layoutSubtreeIfNeeded()
        let welcomeAqua = welcome.errorBox.layer?.backgroundColor
        welcome.appearance = dark
        welcome.layoutSubtreeIfNeeded()
        let welcomeDark = welcome.errorBox.layer?.backgroundColor
        XCTAssertEqual(welcomeAqua, OnboardingPalette.errorBackground.cgColor)
        XCTAssertEqual(welcomeAqua, welcomeDark)

        let importView = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        importView.configure(
            steps: [ImportView.Step(id: "dashboard", title: "Dashboard + days", isOptional: false)],
            inputPath: "/tmp/export",
            dataDir: "/tmp/data"
        )
        importView.setStep(ImportProgress(index: 0, total: 1, stepID: "dashboard", stepTitle: "Dashboard + days", isOptional: false))
        importView.apply(.failed(message: "The Dashboard + days step failed.", details: "exit 1"))
        importView.appearance = light
        importView.layoutSubtreeIfNeeded()
        let rowAqua = String(describing: importView.stepRows[0].layer?.backgroundColor)
        let errorAqua = String(describing: importView.errorBox.layer?.backgroundColor)
        importView.appearance = dark
        importView.layoutSubtreeIfNeeded()
        XCTAssertEqual(rowAqua, String(describing: importView.stepRows[0].layer?.backgroundColor))
        XCTAssertEqual(errorAqua, String(describing: importView.errorBox.layer?.backgroundColor))
        XCTAssertEqual(importView.errorBox.layer?.backgroundColor, OnboardingPalette.errorBackground.cgColor)
        XCTAssertEqual(importView.errorLabel.textColor, OnboardingPalette.errorText)
    }

    func testImportViewStateTransitionsAndCallbacks() throws {
        let view = ImportView(frame: NSRect(x: 0, y: 0, width: 980, height: 720))
        let steps = [
            ImportView.Step(id: "dashboard", title: "Dashboard + days", isOptional: false),
            ImportView.Step(id: "replay", title: "Replay archive", isOptional: false),
            ImportView.Step(id: "discovery", title: "Discovery (optional)", isOptional: true)
        ]
        view.configure(steps: steps, inputPath: "/tmp/export", dataDir: "/tmp/data")
        XCTAssertEqual(view.stepRows.count, 3)
        XCTAssertTrue(view.subtitleLabel.stringValue.contains("/tmp/export"))
        XCTAssertTrue(view.subtitleLabel.stringValue.contains("/tmp/data"))
        XCTAssertEqual(view.state, .idle)
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertTrue(view.openFolderButton.isHidden)
        XCTAssertTrue(view.openDashboardButton.isHidden)

        view.setStep(ImportProgress(index: 0, total: 3, stepID: "dashboard", stepTitle: "Dashboard + days", isOptional: false))
        XCTAssertEqual(view.stepRows.map(\.status), [.active, .pending, .pending])
        XCTAssertFalse(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertTrue(view.progressIndicator.isHidden == false)

        view.appendLog("dashboard: rows_scanned=12")
        view.appendLog("wrote dashboard.json")
        XCTAssertEqual(view.logTextView.string, "dashboard: rows_scanned=12\nwrote dashboard.json")

        view.setStep(ImportProgress(index: 1, total: 3, stepID: "replay", stepTitle: "Replay archive", isOptional: false))
        XCTAssertEqual(view.stepRows.map(\.status), [.done, .active, .pending])

        view.apply(.failed(message: "The Replay archive step failed.", details: "Step: Replay archive (replay)\nExit status: 2"))
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertFalse(view.retryButton.isHidden)
        XCTAssertFalse(view.errorBox.isHidden)
        XCTAssertEqual(view.errorLabel.stringValue, "The Replay archive step failed.")
        XCTAssertTrue(view.errorDetailsLabel.stringValue.contains("Exit status: 2"))
        XCTAssertEqual(view.stepRows.map(\.status), [.done, .failed, .pending])

        var events: [String] = []
        view.onRetry = { events.append("retry") }
        view.retryButton.performClick(nil)
        XCTAssertEqual(events, ["retry"])

        view.apply(.cancelled)
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertFalse(view.chooseFolderButton.isHidden)
        XCTAssertFalse(view.backToWelcomeButton.isHidden)
        XCTAssertEqual(view.stepRows.map(\.status), [.done, .skipped, .pending])

        view.apply(.succeeded(dataDir: "/tmp/data"))
        XCTAssertTrue(view.cancelButton.isHidden)
        XCTAssertTrue(view.retryButton.isHidden)
        XCTAssertFalse(view.openFolderButton.isHidden)
        XCTAssertFalse(view.openDashboardButton.isHidden)
        XCTAssertEqual(view.stepRows.map(\.status), [.done, .done, .done])
        view.onOpenFolder = { events.append("folder") }
        view.onOpenDashboard = { events.append("dashboard") }
        view.openFolderButton.performClick(nil)
        view.openDashboardButton.performClick(nil)
        XCTAssertEqual(events, ["retry", "folder", "dashboard"])

        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.logScrollView.frame.width, 300)
        XCTAssertGreaterThan(view.logScrollView.frame.height, 100)
        XCTAssertGreaterThan(view.titleLabel.frame.width, 100)
        XCTAssertEqual(view.stepRows.count, 3)
    }
}
