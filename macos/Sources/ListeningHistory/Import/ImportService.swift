import Foundation

// MARK: - Errors and progress

enum ImportFailure: Error, Equatable, LocalizedError, Sendable {
    case cancelled
    case missingExport(String)
    case invalidExport(String)
    case invalidConfiguration(String)
    case runnerUnavailable(String)
    case launchFailed(stepID: String, message: String)
    case commandFailed(stepID: String, stepTitle: String, exitCode: Int32, output: String)
    case validationFailed(String)

    var errorDescription: String? { message }

    var message: String {
        switch self {
        case .cancelled:
            return "Import cancelled."
        case .missingExport:
            return "The selected export folder could not be found."
        case .invalidExport:
            return "That folder doesn't look like an Apple Music export. Choose the extracted export folder containing Apple Music Activity."
        case .invalidConfiguration(let detail):
            return "Import configuration error: \(detail)"
        case .runnerUnavailable:
            return "No Python runner is available. Install uv or create analysis/.venv."
        case .launchFailed(let stepID, _):
            return "Could not start the \(stepID) step."
        case .commandFailed(_, let title, _, _):
            return "The \(title) step failed."
        case .validationFailed:
            return "The generated dashboard snapshot could not be validated."
        }
    }

    /// Extra diagnostic text suitable for an expandable error-details label.
    /// Pipeline scripts only emit aggregate counts and paths, never private values.
    var details: String {
        switch self {
        case .cancelled, .missingExport, .invalidExport, .runnerUnavailable:
            return ""
        case .invalidConfiguration(let detail):
            return detail
        case .launchFailed(let stepID, let message):
            return "\(stepID): \(message)"
        case .commandFailed(let stepID, let title, let exitCode, let output):
            var lines = ["Step: \(title) (\(stepID))", "Exit status: \(exitCode)"]
            if !output.isEmpty { lines.append(output) }
            return lines.joined(separator: "\n")
        case .validationFailed(let message):
            return message
        }
    }
}

struct ImportProgress: Equatable, Sendable {
    let index: Int
    let total: Int
    let stepID: String
    let stepTitle: String
    let isOptional: Bool

    var stepNumber: Int { index + 1 }
}

struct ImportCommand: Equatable, Sendable {
    let id: String
    let title: String
    let executable: String
    let arguments: [String]
    let isOptional: Bool

    var displayCommand: String {
        ([executable] + arguments)
            .map { $0.contains(" ") ? "'\($0)'" : $0 }
            .joined(separator: " ")
    }
}

// MARK: - Repository and Python runner resolution

enum RepoRootResolver {
    static func isRepository(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        let analysis = url.appendingPathComponent("analysis").path
        guard fileManager.fileExists(atPath: analysis, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        guard fileManager.fileExists(atPath: url.appendingPathComponent("justfile").path) else {
            return false
        }
        return fileManager.fileExists(atPath: url.appendingPathComponent("analysis/amstats/__init__.py").path)
    }

    static func walkUp(from start: URL, maxDepth: Int = 512) -> [URL] {
        var result: [URL] = []
        var currentPath = start.path
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: currentPath, isDirectory: &isDir)
        if !exists || !isDir.boolValue {
            currentPath = (currentPath as NSString).deletingLastPathComponent
        }
        var visited = Set<String>()
        while !currentPath.isEmpty, result.count < maxDepth {
            // Standardizing the string (not the URL) avoids Foundation's
            // directory-URL trailing slash behavior that can keep producing
            // `/..` parents at the filesystem root.
            let normalized = (currentPath as NSString).standardizingPath
            guard visited.insert(normalized).inserted else { break }
            result.append(URL(fileURLWithPath: normalized))
            if normalized == "/" { break }
            let parent = (normalized as NSString).deletingLastPathComponent
            if parent == normalized || parent.isEmpty { break }
            currentPath = parent
        }
        return result
    }

    /// Resolves the am-stats repository root from `AM_STATS_ROOT`, then by
    /// walking up from the current directory, then from the executable/bundle.
    static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        executablePath: String? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        var seen = Set<String>()
        func consider(_ candidate: URL) -> URL? {
            let url = candidate.standardizedFileURL
            guard seen.insert(url.path).inserted else { return nil }
            return isRepository(url, fileManager: fileManager) ? url : nil
        }

        if let raw = environment["AM_STATS_ROOT"], !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            let url = (expanded as NSString).isAbsolutePath
                ? URL(fileURLWithPath: expanded)
                : cwd.appendingPathComponent(expanded)
            if let found = consider(url) { return found }
        }

        for candidate in walkUp(from: cwd) {
            if let found = consider(candidate) { return found }
        }

        var executableCandidates: [URL] = []
        if let executablePath, !executablePath.isEmpty {
            executableCandidates.append(URL(fileURLWithPath: executablePath))
        }
        if let bundleExecutable = Bundle.main.executableURL {
            let path = bundleExecutable.path
            if executablePath == nil || path != executablePath {
                executableCandidates.append(bundleExecutable)
            }
        }
        for executable in executableCandidates {
            for candidate in walkUp(from: executable) {
                if let found = consider(candidate) { return found }
            }
        }
        return nil
    }
}

enum PythonRunner: Equatable, Sendable {
    case virtualEnvironment(python: URL)
    case uv(executable: URL)

    var usesUV: Bool {
        if case .uv = self { return true }
        return false
    }
}

enum PythonRunnerResolver {
    static let defaultFallbackDirectories: [String] = [
        (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin"),
        "/opt/homebrew/bin",
        "/usr/local/bin"
    ]

    static func resolve(
        repoRoot: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fallbackDirectories: [String] = defaultFallbackDirectories,
        fileManager: FileManager = .default
    ) -> PythonRunner? {
        let venvPython = repoRoot.appendingPathComponent("analysis/.venv/bin/python")
        if fileManager.isExecutableFile(atPath: venvPython.path) {
            return .virtualEnvironment(python: venvPython)
        }

        var searchDirectories: [String] = []
        if let path = environment["PATH"], !path.isEmpty {
            searchDirectories.append(contentsOf: path.split(separator: ":").map(String.init))
        }
        searchDirectories.append(contentsOf: fallbackDirectories)
        var seen = Set<String>()
        for directory in searchDirectories where seen.insert(directory).inserted {
            let uv = URL(fileURLWithPath: directory).appendingPathComponent("uv")
            if fileManager.isExecutableFile(atPath: uv.path) {
                return .uv(executable: uv)
            }
        }
        return nil
    }
}

// MARK: - Export inspection and snapshot validation

enum ExportFolderInspector {
    static let playActivityCSVName = "Apple Music Play Activity.csv"
    static let tracksArchiveName = "Apple Music Library Tracks.json.zip"

    /// True when the folder or one of its descendants looks like an extracted
    /// Apple Music export. Only file names are inspected; no listening data is read.
    static func looksLikeAppleMusicExport(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return false
        }
        var foundPlayActivity = false
        var foundTracksArchive = false
        for case let candidate as URL in enumerator {
            let name = candidate.lastPathComponent
            if name == playActivityCSVName { foundPlayActivity = true }
            if name == tracksArchiveName { foundTracksArchive = true }
            if foundPlayActivity && foundTracksArchive { return true }
            // Depth is naturally bounded by the export layout; stop early for large trees.
            if enumerator.level > 6 { enumerator.skipDescendants() }
        }
        return foundPlayActivity && foundTracksArchive
    }
}

enum SnapshotValidator {
    static func isValid(_ url: URL) -> Bool {
        (try? ListeningDataLoader.load(atPath: url.path)) != nil
    }

    static func errorMessage(for url: URL) -> String? {
        do {
            _ = try ListeningDataLoader.load(atPath: url.path)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    static func validate(_ url: URL) throws {
        do {
            _ = try ListeningDataLoader.load(atPath: url.path)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            throw ImportFailure.validationFailed(message)
        }
    }
}

// MARK: - Process execution

protocol ImportProcessRunning: AnyObject, Sendable {
    var isCancelled: Bool { get }
    func run(
        _ command: ImportCommand,
        environment: [String: String],
        onOutput: @escaping @Sendable (String) -> Void
    ) throws -> Int32
    func cancel()
}

private final class ImportLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let newline = data.firstIndex(of: 0x0A) {
            var slice = data.subdata(in: data.startIndex..<newline)
            data.removeSubrange(data.startIndex...newline)
            if slice.last == 0x0D { slice.removeLast() }
            if let line = String(data: slice, encoding: .utf8) {
                lines.append(line)
            }
        }
        return lines
    }

    func flush() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard !data.isEmpty else { return [] }
        var slice = data
        data.removeAll(keepingCapacity: false)
        if slice.last == 0x0D { slice.removeLast() }
        return String(data: slice, encoding: .utf8).map { [$0] } ?? []
    }
}

final class ProcessImportRunner: ImportProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func run(
        _ command: ImportCommand,
        environment: [String: String],
        onOutput: @escaping @Sendable (String) -> Void
    ) throws -> Int32 {
        lock.lock()
        if cancelled {
            lock.unlock()
            throw ImportFailure.cancelled
        }
        lock.unlock()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        lock.lock()
        if cancelled {
            lock.unlock()
            throw ImportFailure.cancelled
        }
        self.process = process
        lock.unlock()

        let buffer = ImportLineBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            for line in buffer.append(data) {
                onOutput(line)
            }
        }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            lock.lock()
            if self.process === process { self.process = nil }
            let wasCancelled = cancelled
            lock.unlock()
            if wasCancelled { throw ImportFailure.cancelled }
            throw ImportFailure.launchFailed(stepID: command.id, message: error.localizedDescription)
        }

        process.waitUntilExit()

        pipe.fileHandleForReading.readabilityHandler = nil
        let remainder = pipe.fileHandleForReading.readDataToEndOfFile()
        for line in buffer.append(remainder) + buffer.flush() {
            onOutput(line)
        }

        lock.lock()
        if self.process === process { self.process = nil }
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled { throw ImportFailure.cancelled }
        return process.terminationStatus
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let process = self.process
        lock.unlock()
        if let process, process.isRunning {
            process.terminate()
        }
    }
}

private final class CapturedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private let limit: Int

    init(limit: Int = 240) { self.limit = limit }

    func append(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append(line)
        if lines.count > limit {
            lines.removeFirst(lines.count - limit)
        }
    }

    func snapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

// MARK: - ImportService

struct ImportService: Sendable {
    let repoRoot: URL
    let python: PythonRunner
    let baseEnvironment: [String: String]
    let fallbackDirectories: [String]
    let musicLibraryExport: (@Sendable (URL) throws -> Void)?

    init(
        repoRoot: URL,
        python: PythonRunner,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        fallbackDirectories: [String] = PythonRunnerResolver.defaultFallbackDirectories,
        musicLibraryExport: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.repoRoot = repoRoot.standardizedFileURL
        self.python = python
        self.baseEnvironment = baseEnvironment
        self.fallbackDirectories = fallbackDirectories
        self.musicLibraryExport = musicLibraryExport
    }

    static func resolve(
        repoRoot: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        executablePath: String? = nil,
        fallbackDirectories: [String] = PythonRunnerResolver.defaultFallbackDirectories
    ) throws -> ImportService {
        let root = repoRoot ?? RepoRootResolver.resolve(
            environment: environment,
            cwd: cwd,
            executablePath: executablePath
        )
        guard let root else {
            throw ImportFailure.invalidConfiguration(
                "Could not locate the am-stats repository (expected analysis/ and justfile). Set AM_STATS_ROOT or run from inside the repository."
            )
        }
        guard let runner = PythonRunnerResolver.resolve(
            repoRoot: root,
            environment: environment,
            fallbackDirectories: fallbackDirectories
        ) else {
            throw ImportFailure.runnerUnavailable(
                "No Python runner found. Install uv or create analysis/.venv."
            )
        }
        return ImportService(
            repoRoot: root,
            python: runner,
            baseEnvironment: environment,
            fallbackDirectories: fallbackDirectories,
            musicLibraryExport: { try MusicLibrarySnapshot.export(to: $0) }
        )
    }

    /// Environment for child pipeline processes. Ensures offline uv runs and a
    /// PATH that includes common Homebrew/user-local install locations.
    var processEnvironment: [String: String] {
        var env = baseEnvironment
        var pathComponents = fallbackDirectories
        if let path = env["PATH"], !path.isEmpty {
            pathComponents.append(path)
        } else {
            pathComponents.append("/usr/bin:/bin:/usr/sbin:/sbin")
        }
        var seen = Set<String>()
        env["PATH"] = pathComponents
            .flatMap { $0.split(separator: ":").map(String.init) }
            .filter { seen.insert($0).inserted }
            .joined(separator: ":")
        let analysisDir = repoRoot.appendingPathComponent("analysis").path
        if let existing = env["PYTHONPATH"], !existing.isEmpty {
            env["PYTHONPATH"] = "\(analysisDir):\(existing)"
        } else {
            env["PYTHONPATH"] = analysisDir
        }
        env["UV_OFFLINE"] = "1"
        env["UV_NO_PROGRESS"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    private func makeCommand(
        id: String,
        title: String,
        module: String,
        arguments: [String],
        requiresML: Bool,
        isOptional: Bool
    ) -> ImportCommand {
        let analysisDir = repoRoot.appendingPathComponent("analysis")
        switch python {
        case .virtualEnvironment(let pythonURL):
            return ImportCommand(
                id: id,
                title: title,
                executable: pythonURL.path,
                arguments: ["-m", module] + arguments,
                isOptional: isOptional
            )
        case .uv(let uvURL):
            var uvArguments = ["run", "--project", analysisDir.path]
            if requiresML {
                uvArguments.append(contentsOf: ["--extra", "ml"])
            }
            uvArguments.append(contentsOf: ["python", "-m", module])
            uvArguments.append(contentsOf: arguments)
            return ImportCommand(
                id: id,
                title: title,
                executable: uvURL.path,
                arguments: uvArguments,
                isOptional: isOptional
            )
        }
    }

    /// Full plan in execution order. Every script receives explicit input/output
    /// flags writing into the chosen data directory; no repository defaults are used.
    func commands(
        input: URL,
        dataDir: URL,
        skipDiscovery: Bool = false,
        musicLibrary: URL? = nil,
        itunesCache: URL? = nil
    ) -> [ImportCommand] {
        let inputPath = input.standardizedFileURL.path
        let dataPath = dataDir.standardizedFileURL.path
        let dashboard = (dataPath as NSString).appendingPathComponent("dashboard.json")
        let days = (dataPath as NSString).appendingPathComponent("days.json")
        let replay = (dataPath as NSString).appendingPathComponent("replay.json")
        let insights = (dataPath as NSString).appendingPathComponent("insights.json")
        let statistics = (dataPath as NSString).appendingPathComponent("statistics.json")
        let songs = (dataPath as NSString).appendingPathComponent("songs.json")
        let songBehavior = (dataPath as NSString).appendingPathComponent("song_behavior.json")
        let erasPrefix = (dataPath as NSString).appendingPathComponent("eras")
        let libraryInsights = (dataPath as NSString).appendingPathComponent("library_insights.json")
        let topography = (dataPath as NSString).appendingPathComponent("topography.json")
        let discovery = (dataPath as NSString).appendingPathComponent("discovery.json")

        var plan: [ImportCommand] = [
            makeCommand(
                id: "dashboard",
                title: "Dashboard + days",
                module: "amstats.identity.reconcile",
                arguments: [
                    "--input", inputPath,
                    "--output", (dataPath as NSString).appendingPathComponent("reconciliation.json"),
                    "--dashboard-output", dashboard,
                    "--days-output", days
                ]
                    + (musicLibrary.map { ["--music-library", $0.path] } ?? [])
                    + (itunesCache.map { ["--itunes-cache", $0.path] } ?? []),
                requiresML: false,
                isOptional: false
            ),
            makeCommand(
                id: "replay",
                title: "Replay archive",
                module: "amstats.reports.replay",
                arguments: ["--input", inputPath, "--output", replay,
                            "--staged-database", dataDir.appendingPathComponent("listening.duckdb").path],
                requiresML: false,
                isOptional: false
            ),
            makeCommand(
                id: "insights",
                title: "Insights",
                module: "amstats.reports.insights",
                arguments: ["--input", replay, "--output", insights],
                requiresML: false,
                isOptional: false
            ),
            makeCommand(
                id: "statistics",
                title: "Statistics",
                module: "amstats.metrics.statistics_export",
                arguments: [
                    "--input", inputPath,
                    "--output", statistics,
                    "--weekdays"
                ],
                requiresML: false,
                isOptional: false
            ),
            makeCommand(
                id: "songs",
                title: "Songs",
                module: "amstats.metrics.song_explorer",
                arguments: ["--input", inputPath, "--output", songs,
                            "--staged-database", dataDir.appendingPathComponent("listening.duckdb").path],
                requiresML: false,
                isOptional: false
            ),
            makeCommand(
                id: "song_behavior",
                title: "Song behavior",
                module: "amstats.metrics.song_behavior",
                arguments: ["--input", inputPath, "--output", songBehavior],
                requiresML: false,
                isOptional: false
            ),
            makeCommand(
                id: "eras",
                title: "Listening eras",
                module: "amstats.reports.eras",
                arguments: ["--input", inputPath, "--output-prefix", erasPrefix,
                            "--staged-database", dataDir.appendingPathComponent("listening.duckdb").path],
                requiresML: false,
                isOptional: false
            ),
            makeCommand(
                id: "library_insights",
                title: "Library insights (optional)",
                module: "amstats.reports.library_insights",
                arguments: ["--input", inputPath, "--output", libraryInsights,
                            "--staged-database", dataDir.appendingPathComponent("listening.duckdb").path],
                requiresML: false,
                isOptional: true
            ),
            makeCommand(
                id: "topography",
                title: "Listening topography (optional)",
                module: "amstats.metrics.topography",
                arguments: ["--input", inputPath, "--output", topography],
                requiresML: false,
                isOptional: true
            )
        ]
        if !skipDiscovery {
            plan.append(
                makeCommand(
                    id: "discovery",
                    title: "Discovery (optional)",
                    module: "amstats.discovery.discovery",
                    arguments: ["--input", inputPath, "--output", discovery],
                    requiresML: true,
                    isOptional: true
                )
            )
        }
        return plan
    }

    /// Runs the full pipeline synchronously on the calling thread. UI callers
    /// invoke this from a background queue and forward callbacks to the main thread.
    @discardableResult
    func runPipeline(
        input: URL,
        dataDir: URL,
        skipDiscovery: Bool = false,
        runner: any ImportProcessRunning,
        onProgress: (@Sendable (ImportProgress) -> Void)? = nil,
        onOutput: @escaping @Sendable (String) -> Void = { _ in }
    ) throws -> URL {
        let fm = FileManager.default
        let inputURL = input.standardizedFileURL
        let dataURL = dataDir.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: inputURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ImportFailure.missingExport(inputURL.path)
        }
        do {
            try fm.createDirectory(at: dataURL, withIntermediateDirectories: true)
        } catch {
            throw ImportFailure.invalidConfiguration("Could not create data directory: \(error.localizedDescription)")
        }

        let generation = try SnapshotGeneration(root: dataURL, input: inputURL)
        var published = false
        defer {
            if !published { try? fm.removeItem(at: generation.directory) }
        }
        var successful = Set<String>()
        let musicSnapshot = generation.directory.appendingPathComponent("music-library-temporary.json")
        // The reconciliation overlay holds row-keyed private metadata and is not a published report.
        let reconciliation = generation.directory.appendingPathComponent("reconciliation.json")
        func removeTemporaryFile(_ url: URL) throws {
            guard fm.fileExists(atPath: url.path) else { return }
            do {
                try fm.removeItem(at: url)
            } catch {
                throw ImportFailure.validationFailed(
                    "Could not remove temporary import file \(url.lastPathComponent): \(error.localizedDescription)"
                )
            }
        }
        var availableMusicSnapshot: URL?
        if let musicLibraryExport {
            if runner.isCancelled { throw ImportFailure.cancelled }
            do {
                try musicLibraryExport(musicSnapshot)
                availableMusicSnapshot = musicSnapshot
                onOutput("Music library metadata available for artist matching.")
            } catch {
                try removeTemporaryFile(musicSnapshot)
                onOutput("Music library unavailable; continuing with export metadata.")
            }
        }
        let candidateITunesCache = dataURL.appendingPathComponent("itunes-lookup/cache.json")
        var cacheIsDirectory: ObjCBool = false
        let availableITunesCache: URL? = (
            fm.fileExists(atPath: candidateITunesCache.path, isDirectory: &cacheIsDirectory)
            && !cacheIsDirectory.boolValue
            && fm.isReadableFile(atPath: candidateITunesCache.path)
        ) ? candidateITunesCache : nil
        if availableITunesCache != nil {
            onOutput("iTunes lookup cache available for artist and genre matching.")
        }
        let plan = commands(
            input: inputURL,
            dataDir: generation.directory,
            skipDiscovery: skipDiscovery,
            musicLibrary: availableMusicSnapshot,
            itunesCache: availableITunesCache
        )
        let environment = processEnvironment
        for (index, command) in plan.enumerated() {
            if runner.isCancelled { throw ImportFailure.cancelled }
            onProgress?(ImportProgress(
                index: index,
                total: plan.count,
                stepID: command.id,
                stepTitle: command.title,
                isOptional: command.isOptional
            ))
            let captured = CapturedLines()
            let exitCode: Int32
            do {
                exitCode = try runner.run(command, environment: environment) { line in
                    captured.append(line)
                    onOutput(line)
                }
            } catch let failure as ImportFailure {
                if failure == .cancelled { throw failure }
                if command.isOptional {
                    onOutput("Optional step \(command.title) skipped: \(failure.message)")
                    continue
                }
                throw failure
            }
            if runner.isCancelled { throw ImportFailure.cancelled }
            if exitCode != 0 {
                if command.isOptional {
                    onOutput("Optional step \(command.title) skipped (exit \(exitCode)).")
                    continue
                }
                throw ImportFailure.commandFailed(
                    stepID: command.id,
                    stepTitle: command.title,
                    exitCode: exitCode,
                    output: captured.snapshot()
                )
            }
            successful.insert(command.id)
        }
        if runner.isCancelled { throw ImportFailure.cancelled }
        let database = generation.directory.appendingPathComponent("listening.duckdb")
        if fm.fileExists(atPath: database.path) {
            try ReplayArchive.validateStaged(database: database)
        }
        // Remove temporary inputs before publication; cleanup failure must not publish.
        try removeTemporaryFile(musicSnapshot)
        try removeTemporaryFile(reconciliation)
        let dashboardURL = try generation.publish(successful: successful, cancelled: { runner.isCancelled })
        published = true
        return dashboardURL
    }
}

// MARK: - Snapshot path preparation (CLI and headless modes)

enum SnapshotPreparer {
    static func resolveInputPath(_ raw: String, repoRoot: URL?, cwd: URL) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if (expanded as NSString).isAbsolutePath {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        let cwdCandidate = cwd.appendingPathComponent(expanded).standardizedFileURL
        let rootCandidate = repoRoot?.appendingPathComponent(expanded).standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: cwdCandidate.path) { return cwdCandidate }
        if let rootCandidate, fm.fileExists(atPath: rootCandidate.path) { return rootCandidate }
        return rootCandidate ?? cwdCandidate
    }

    static func resolveSnapshotPath(_ raw: String, repoRoot: URL?, cwd: URL) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if (expanded as NSString).isAbsolutePath {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        let cwdCandidate = cwd.appendingPathComponent(expanded).standardizedFileURL
        let rootCandidate = repoRoot?.appendingPathComponent(expanded).standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: cwdCandidate.path) { return cwdCandidate }
        if let rootCandidate, fm.fileExists(atPath: rootCandidate.path) { return rootCandidate }
        return cwdCandidate
    }

    /// Relative data directories resolve against the repository root so
    /// `--data-dir analysis/local` and `--data-dir local/test` behave the same
    /// from the repo root and from `macos/run.command`.
    static func resolveDataDirectory(_ raw: String?, repoRoot: URL?, cwd: URL) throws -> URL {
        if let raw, !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            if (expanded as NSString).isAbsolutePath {
                return URL(fileURLWithPath: expanded).standardizedFileURL
            }
            if let repoRoot {
                return repoRoot.appendingPathComponent(expanded).standardizedFileURL
            }
            return cwd.appendingPathComponent(expanded).standardizedFileURL
        }
        guard let repoRoot else {
            throw ImportFailure.invalidConfiguration("Could not locate the am-stats repository to resolve the default data directory.")
        }
        return repoRoot.appendingPathComponent("analysis/local").standardizedFileURL
    }

    /// Resolves the dashboard snapshot for CLI/headless use, running the import
    /// pipeline when appropriate. An explicit input requires a matching source.
    static func resolveSnapshotPath(
        options: LaunchOptions,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        executablePath: String? = nil,
        forcePipeline: Bool = false,
        fallbackDirectories: [String] = PythonRunnerResolver.defaultFallbackDirectories,
        runnerFactory: @escaping @Sendable () -> any ImportProcessRunning = { ProcessImportRunner() },
        onProgress: (@Sendable (ImportProgress) -> Void)? = nil,
        onOutput: @escaping @Sendable (String) -> Void = { _ in }
    ) throws -> URL {
        let repoRoot = RepoRootResolver.resolve(
            environment: environment,
            cwd: cwd,
            executablePath: executablePath
        )
        let explicitSnapshot = options.snapshotPath.map {
            resolveSnapshotPath($0, repoRoot: repoRoot, cwd: cwd)
        }
        let shouldForce = forcePipeline || options.generate || options.importOnly
        let defaultInputPath: String? = {
            if options.inputPath == nil && (options.generate || options.importOnly) && explicitSnapshot == nil {
                return "temp"
            }
            return options.inputPath
        }()

        if let explicitSnapshot, defaultInputPath == nil {
            return explicitSnapshot
        }
        if options.noGenerate {
            if let explicitSnapshot { return explicitSnapshot }
            let dataDir = try resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd)
            let input = defaultInputPath.map { resolveInputPath($0, repoRoot: repoRoot, cwd: cwd) }
            return try SnapshotGeneration.current(in: dataDir, matching: input)
        }
        if explicitSnapshot != nil && !shouldForce {
            return explicitSnapshot!
        }

        guard let inputRaw = defaultInputPath else {
            // No input and no explicit snapshot: default data dir dashboard.
            let dataDir = try resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd)
            return try SnapshotGeneration.current(in: dataDir)
        }
        guard let repoRoot else {
            throw ImportFailure.invalidConfiguration(
                "Could not locate the am-stats repository (expected analysis/ and justfile). Set AM_STATS_ROOT or run from inside the repository."
            )
        }
        let dataDir = try resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd)
        let inputURL = resolveInputPath(inputRaw, repoRoot: repoRoot, cwd: cwd)

        if !shouldForce, let dashboardURL = try? SnapshotGeneration.current(in: dataDir, matching: inputURL),
           SnapshotValidator.isValid(dashboardURL) {
            return dashboardURL
        }
        guard ExportFolderInspector.looksLikeAppleMusicExport(inputURL) else {
            throw ImportFailure.invalidExport(inputURL.path)
        }
        let service = try ImportService.resolve(
            repoRoot: repoRoot,
            environment: environment,
            cwd: cwd,
            executablePath: executablePath,
            fallbackDirectories: fallbackDirectories
        )
        let runner = runnerFactory()
        return try service.runPipeline(
            input: inputURL,
            dataDir: dataDir,
            skipDiscovery: options.skipDiscovery,
            runner: runner,
            onProgress: onProgress,
            onOutput: onOutput
        )
    }
}
