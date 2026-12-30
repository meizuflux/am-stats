import DuckDB
import Foundation


enum ImportFailure: Error, Equatable, LocalizedError, Sendable {
    case cancelled
    case missingExport(String)
    case invalidExport(String)
    case invalidConfiguration(String)
    case runnerUnavailable(String)
    case launchFailed(stepID: String, message: String)
    case commandFailed(stepID: String, stepTitle: String, exitCode: Int32, output: String)
    case validationFailed(String)
    case pipelineError(ImportStructuredError)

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
        case .pipelineError(let error):
            return error.message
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
        case .pipelineError(let error):
            return error.details ?? ""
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
    case bundled(python: URL, analysisDirectory: URL)
    case virtualEnvironment(python: URL)
    case uv(executable: URL)

    var usesUV: Bool {
        if case .uv = self { return true }
        return false
    }

    var isBundled: Bool {
        if case .bundled = self { return true }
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
        resourceURL: URL? = Bundle.main.resourceURL,
        fileManager: FileManager = .default
    ) -> PythonRunner? {
        if let bundled = BundledRuntimeResolver.resolve(resourceURL: resourceURL, fileManager: fileManager) {
            return .bundled(python: bundled.pythonExecutable, analysisDirectory: bundled.analysisDirectory)
        }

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


enum ExportFolderInspector {
    static let playActivityCSVName = "Apple Music Play Activity.csv"
    static let tracksArchiveName = "Apple Music Library Tracks.json.zip"
    static let requiredFileNames = [playActivityCSVName, tracksArchiveName]
    static let optionalFileNames = [
        "Apple Music - Play History Daily Tracks.csv",
        "Apple Music Library Playlists.json.zip",
        "Apple Music Library Import Tracks.json.zip",
        "Apple Music Library Import Playlists.json.zip",
        "Apple Music Library Albums.json.zip",
        "Apple Music Library Artists.json.zip",
        "Apple Music Library Activity.json.zip",
        "Apple Music - Favorites.csv"
    ]

    static func inspect(_ url: URL, fileManager: FileManager = .default) -> ExportFolderInspection {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return ExportFolderInspection(
                isArchive: false,
                foundFiles: [],
                missingRequiredFiles: requiredFileNames,
                optionalFilesPresent: [],
                missingOptionalFiles: optionalFileNames,
                message: "The selected export could not be found."
            )
        }
        let isArchive = !isDirectory.boolValue
        let names: [String]
        if isDirectory.boolValue {
            names = directoryFileNames(url, fileManager: fileManager)
        } else {
            names = archiveMemberNames(url) ?? []
        }
        let foundSet = Set(names)
        let found = requiredFileNames.filter { foundSet.contains($0) }
        let missingRequired = requiredFileNames.filter { !foundSet.contains($0) }
        let optionalPresent = optionalFileNames.filter { foundSet.contains($0) }
        let missingOptional = optionalFileNames.filter { !foundSet.contains($0) }
        let message: String
        if isArchive && names.isEmpty {
            message = "The selected ZIP archive could not be read. Choose the extracted export folder or a valid export ZIP archive."
        } else if missingRequired.count == requiredFileNames.count {
            message = "The selected export is missing Apple Music Play Activity.csv and Apple Music Library Tracks.json.zip. Choose the extracted Apple Music Activity export folder or its .zip archive."
        } else if let missing = missingRequired.first {
            message = "The selected export is missing \(missing). Export the full Apple Music Activity archive and try again."
        } else {
            message = "Found the required Apple Music Activity export files."
        }
        return ExportFolderInspection(
            isArchive: isArchive,
            foundFiles: found + optionalPresent,
            missingRequiredFiles: missingRequired,
            optionalFilesPresent: optionalPresent,
            missingOptionalFiles: missingOptional,
            message: message
        )
    }

    /// True when the folder or `.zip` archive looks like an Apple Music
    /// export. Kept compatible with earlier callers.
    static func looksLikeAppleMusicExport(_ url: URL, fileManager: FileManager = .default) -> Bool {
        inspect(url, fileManager: fileManager).isValid
    }

    private static func directoryFileNames(_ url: URL, fileManager: FileManager) -> [String] {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        var names: [String] = []
        var found = Set<String>()
        for case let candidate as URL in enumerator {
            let name = candidate.lastPathComponent
            if requiredFileNames.contains(name) || optionalFileNames.contains(name) {
                if found.insert(name).inserted { names.append(name) }
            }
            if enumerator.level > 6 { enumerator.skipDescendants() }
        }
        return names
    }

    private static let maxNestedArchiveDepth = 2
    private static let maxNestedArchivesInspected = 16
    private static let maxNestedArchiveBytes = 1024 * 1024 * 1024

    private static func archiveMemberNames(_ url: URL) -> [String]? {
        var remainingArchives = maxNestedArchivesInspected
        var remainingBytes = maxNestedArchiveBytes
        return archiveMemberNames(
            url,
            depth: 0,
            remainingArchives: &remainingArchives,
            remainingBytes: &remainingBytes
        )
    }

    private static func isNestedWrapperZipMember(_ memberPath: String) -> Bool {
        if memberPath.isEmpty || memberPath.contains("\0") || memberPath.hasPrefix("/") || memberPath.hasPrefix("-") {
            return false
        }
        let normalized = memberPath.replacingOccurrences(of: "\\", with: "/")
        let parts = normalized.split(separator: "/").map(String.init)
        if parts.isEmpty || parts.contains("..") || parts.contains("__MACOSX") || parts.contains(where: { $0.hasPrefix("._") }) {
            return false
        }
        let lower = parts.last?.lowercased() ?? ""
        return lower.hasSuffix(".zip") && !lower.hasSuffix(".json.zip")
    }

    private static func escapeUnzipPattern(_ memberPath: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(memberPath.count)
        for scalar in memberPath {
            if scalar == "\\" || scalar == "*" || scalar == "?" || scalar == "[" || scalar == "]" {
                escaped.append("\\")
            }
            escaped.append(scalar)
        }
        return escaped
    }

    private static func extractMemberToTempFile(
        archiveURL: URL,
        memberPath: String,
        remainingBytes: inout Int
    ) -> URL? {
        guard remainingBytes > 0 else { return nil }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("amstats-inspect-\(UUID().uuidString).zip")
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let writer = try? FileHandle(forWritingTo: tempURL) else {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archiveURL.path, escapeUnzipPattern(memberPath)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
        var exceeded = false
        let reader = pipe.fileHandleForReading
        while true {
            let chunk = reader.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { break }
            if chunk.count > remainingBytes {
                exceeded = true
                try? reader.close()
                process.terminate()
                break
            }
            remainingBytes -= chunk.count
            writer.write(chunk)
        }
        try? writer.close()
        process.waitUntilExit()
        if exceeded || process.terminationStatus != 0 {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
        return tempURL
    }

    private static func archiveMemberNames(
        _ url: URL,
        depth: Int,
        remainingArchives: inout Int,
        remainingBytes: inout Int
    ) -> [String]? {
        guard url.pathExtension.lowercased() == "zip" else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let memberPaths = text.split(whereSeparator: \.isNewline).map(String.init)
        var names = memberPaths.map { ($0 as NSString).lastPathComponent }
        var nameSet = Set(names)
        if requiredFileNames.allSatisfy(nameSet.contains) || depth >= maxNestedArchiveDepth {
            return names
        }
        let nestedMembers = memberPaths.filter(isNestedWrapperZipMember).sorted()
        for member in nestedMembers {
            if requiredFileNames.allSatisfy(nameSet.contains) || remainingArchives <= 0 || remainingBytes <= 0 {
                break
            }
            remainingArchives -= 1
            guard let tempURL = extractMemberToTempFile(
                archiveURL: url,
                memberPath: member,
                remainingBytes: &remainingBytes
            ) else {
                continue
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }
            if let innerNames = archiveMemberNames(
                tempURL,
                depth: depth + 1,
                remainingArchives: &remainingArchives,
                remainingBytes: &remainingBytes
            ) {
                names.append(contentsOf: innerNames)
                nameSet.formUnion(innerNames)
            }
        }
        return names
    }
}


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

private final class ImportLineStore: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(contentsOf newLines: [String]) {
        guard !newLines.isEmpty else { return }
        lock.lock()
        lines.append(contentsOf: newLines)
        lock.unlock()
    }

    func takeAll() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let result = lines
        lines.removeAll(keepingCapacity: false)
        return result
    }
}

final class ProcessImportRunner: ImportProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var activePID: pid_t?
    private var cancelled = false
    private let terminationGraceSeconds: TimeInterval

    init(terminationGraceSeconds: TimeInterval = 1.5) {
        self.terminationGraceSeconds = terminationGraceSeconds
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private static func cStringArray(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] {
        var result = strings.map { strdup($0) }
        result.append(nil)
        return result
    }

    private static func freeCStringArray(_ values: [UnsafeMutablePointer<CChar>?]) {
        for pointer in values {
            if let pointer { free(pointer) }
        }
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

        var stdoutFDs: [Int32] = [-1, -1]
        guard pipe(&stdoutFDs) == 0, stdoutFDs[0] >= 0, stdoutFDs[1] >= 0 else {
            throw ImportFailure.launchFailed(stepID: command.id, message: "Could not create output pipe.")
        }
        let stdoutReadFD = stdoutFDs[0]
        let stdoutWriteFD = stdoutFDs[1]
        var stderrFDs: [Int32] = [-1, -1]
        guard pipe(&stderrFDs) == 0, stderrFDs[0] >= 0, stderrFDs[1] >= 0 else {
            close(stdoutReadFD)
            close(stdoutWriteFD)
            throw ImportFailure.launchFailed(stepID: command.id, message: "Could not create error pipe.")
        }
        let stderrReadFD = stderrFDs[0]
        let stderrWriteFD = stderrFDs[1]

        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }

        let flags = Int16(POSIX_SPAWN_SETPGROUP)
        posix_spawnattr_setflags(&attributes, flags)
        // A process group id of 0 places the child in its own group whose id
        // equals the child pid, so cancellation can signal the whole tree.
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutWriteFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stderrWriteFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, stdoutReadFD)
        posix_spawn_file_actions_addclose(&actions, stdoutWriteFD)
        posix_spawn_file_actions_addclose(&actions, stderrReadFD)
        posix_spawn_file_actions_addclose(&actions, stderrWriteFD)

        let argvStrings = [command.executable] + command.arguments
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var argv = Self.cStringArray(argvStrings)
        var envp = Self.cStringArray(envStrings)
        defer {
            Self.freeCStringArray(argv)
            Self.freeCStringArray(envp)
        }

        var pid: pid_t = 0
        let spawnResult: Int32 = argv.withUnsafeMutableBufferPointer { argvBuffer in
            envp.withUnsafeMutableBufferPointer { envpBuffer in
                posix_spawn(
                    &pid,
                    command.executable,
                    &actions,
                    &attributes,
                    argvBuffer.baseAddress,
                    envpBuffer.baseAddress
                )
            }
        }
        close(stdoutWriteFD)
        close(stderrWriteFD)
        guard spawnResult == 0, pid > 0 else {
            close(stdoutReadFD)
            close(stderrReadFD)
            if isCancelled { throw ImportFailure.cancelled }
            throw ImportFailure.launchFailed(
                stepID: command.id,
                message: String(cString: strerror(spawnResult))
            )
        }

        lock.lock()
        activePID = pid
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            terminateGroup(pid: pid, signal: SIGTERM)
        }

        let stdoutHandle = FileHandle(fileDescriptor: stdoutReadFD, closeOnDealloc: true)
        let stderrHandle = FileHandle(fileDescriptor: stderrReadFD, closeOnDealloc: true)
        let stdoutBuffer = ImportLineBuffer()
        let stderrBuffer = ImportLineBuffer()
        let stderrLines = ImportLineStore()
        stdoutHandle.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            for line in stdoutBuffer.append(data) {
                onOutput(line)
            }
        }
        stderrHandle.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            stderrLines.append(contentsOf: stderrBuffer.append(data))
        }

        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}

        stdoutHandle.readabilityHandler = nil
        stderrHandle.readabilityHandler = nil
        let stdoutRemainder = stdoutHandle.readDataToEndOfFile()
        for line in stdoutBuffer.append(stdoutRemainder) + stdoutBuffer.flush() {
            onOutput(line)
        }
        let stderrRemainder = stderrHandle.readDataToEndOfFile()
        stderrLines.append(contentsOf: stderrBuffer.append(stderrRemainder) + stderrBuffer.flush())
        try? stdoutHandle.close()
        try? stderrHandle.close()
        // Deliver stderr diagnostics only after stdout is fully drained so
        // compiler/library warnings can never interleave with JSONL frames.
        for line in stderrLines.takeAll() {
            onOutput(line)
        }

        lock.lock()
        if activePID == pid { activePID = nil }
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled { throw ImportFailure.cancelled }
        let signalNumber = status & 0x7f
        if signalNumber == 0 {
            return (status >> 8) & 0xff
        }
        return 128 + signalNumber
    }

    private func terminateGroup(pid: pid_t, signal: Int32) {
        // Signal both the group and the leader for safety if the child exited
        // between spawn and setpgid scheduling.
        _ = kill(-pid, signal)
        _ = kill(pid, signal)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let pid = activePID
        lock.unlock()
        guard let pid else { return }
        terminateGroup(pid: pid, signal: SIGTERM)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + terminationGraceSeconds
        ) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillRunning = self.activePID == pid
            self.lock.unlock()
            if stillRunning {
                self.terminateGroup(pid: pid, signal: SIGKILL)
            }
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

private final class PipelineProgressTranslator: @unchecked Sendable {
    private let lock = NSLock()
    private var enabledStages: [ImportStageSpec] = []
    private var successful = Set<String>()
    private var completedStages = Set<String>()
    private var structuredError: ImportStructuredError?
    private var summary: ImportSummary?
    private let baseTimestampMs: Int
    private var lastTimestampMs: Int
    private let onEvent: (@Sendable (ImportProgressEvent) -> Void)?
    private let onProgress: (@Sendable (ImportProgress) -> Void)?
    private let onOutput: @Sendable (String) -> Void

    init(
        baseTimestampMs: Int = 0,
        onEvent: (@Sendable (ImportProgressEvent) -> Void)?,
        onProgress: (@Sendable (ImportProgress) -> Void)?,
        onOutput: @escaping @Sendable (String) -> Void
    ) {
        let clampedBase = max(0, baseTimestampMs)
        self.baseTimestampMs = clampedBase
        self.lastTimestampMs = clampedBase
        self.onEvent = onEvent
        self.onProgress = onProgress
        self.onOutput = onOutput
    }

    static func reportNames(for stage: String) -> Set<String> {
        switch stage {
        case "library_insights": return ["library_insights"]
        default: return []
        }
    }

    func consume(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let rawEvent = try? JSONDecoder().decode(ImportProgressEvent.self, from: data) else {
            onOutput(line)
            return
        }
        let adjustedTsMs: Int
        lock.lock()
        let candidate = baseTimestampMs + max(0, rawEvent.tsMs)
        adjustedTsMs = max(lastTimestampMs, candidate)
        lastTimestampMs = adjustedTsMs
        lock.unlock()
        let event = rawEvent.withTimestamp(adjustedTsMs)
        onEvent?(event)
        switch event.type {
        case .plan:
            if let stages = event.stages {
                lock.lock()
                enabledStages = stages.filter(\.enabled)
                lock.unlock()
            }
        case .stage:
            guard let stageID = event.stage else { break }
            if event.stageStatus == .started {
                lock.lock()
                let stages = enabledStages
                lock.unlock()
                if let index = stages.firstIndex(where: { $0.id == stageID }) {
                    onProgress?(ImportProgress(
                        index: index,
                        total: max(1, stages.count),
                        stepID: stageID,
                        stepTitle: stages[index].title,
                        isOptional: stages[index].optional
                    ))
                } else {
                    onProgress?(ImportProgress(
                        index: 0,
                        total: max(1, stages.count),
                        stepID: stageID,
                        stepTitle: stageID,
                        isOptional: false
                    ))
                }
            }
            if event.stageStatus == .done {
                let names = Self.reportNames(for: stageID)
                lock.lock()
                completedStages.insert(stageID)
                successful.formUnion(names)
                lock.unlock()
            }
        case .log:
            if let message = event.message {
                onOutput(message)
            }
        case .complete:
            if let value = event.summary {
                lock.lock()
                summary = value
                lock.unlock()
            }
        case .error:
            if let error = event.structuredError {
                lock.lock()
                structuredError = error
                lock.unlock()
            }
        case .phase, .progress:
            break
        }
    }

    func snapshot() -> (error: ImportStructuredError?, successful: Set<String>, completedStages: Set<String>, summary: ImportSummary?) {
        lock.lock()
        defer { lock.unlock() }
        return (structuredError, successful, completedStages, summary)
    }
}


struct ImportService: Sendable {
    let repoRoot: URL
    let python: PythonRunner
    let baseEnvironment: [String: String]
    let fallbackDirectories: [String]
    let musicLibraryExport: (@Sendable (URL) throws -> Void)?
    let exportPlaylistArtwork: Bool

    init(
        repoRoot: URL,
        python: PythonRunner,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        fallbackDirectories: [String] = PythonRunnerResolver.defaultFallbackDirectories,
        musicLibraryExport: (@Sendable (URL) throws -> Void)? = nil,
        exportPlaylistArtwork: Bool = false
    ) {
        self.repoRoot = repoRoot.standardizedFileURL
        self.python = python
        self.baseEnvironment = baseEnvironment
        self.fallbackDirectories = fallbackDirectories
        self.musicLibraryExport = musicLibraryExport
        self.exportPlaylistArtwork = exportPlaylistArtwork
    }

    static func resolve(
        repoRoot: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        executablePath: String? = nil,
        fallbackDirectories: [String] = PythonRunnerResolver.defaultFallbackDirectories,
        resourceURL: URL? = Bundle.main.resourceURL
    ) throws -> ImportService {
        if repoRoot == nil,
           let bundled = BundledRuntimeResolver.resolve(resourceURL: resourceURL) {
            return ImportService(
                repoRoot: bundled.analysisDirectory.deletingLastPathComponent(),
                python: .bundled(
                    python: bundled.pythonExecutable,
                    analysisDirectory: bundled.analysisDirectory
                ),
                baseEnvironment: environment,
                fallbackDirectories: fallbackDirectories,
                musicLibraryExport: { try MusicLibrarySnapshot.export(to: $0) },
                exportPlaylistArtwork: true
            )
        }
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
            fallbackDirectories: fallbackDirectories,
            resourceURL: resourceURL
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
            musicLibraryExport: { try MusicLibrarySnapshot.export(to: $0) },
            exportPlaylistArtwork: true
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
        let analysisDir: String
        switch python {
        case .bundled(_, let bundledAnalysisDir):
            analysisDir = bundledAnalysisDir.path
            env["PYTHONNOUSERSITE"] = "1"
            env["PYTHONDONTWRITEBYTECODE"] = "1"
        case .virtualEnvironment, .uv:
            analysisDir = repoRoot.appendingPathComponent("analysis").path
        }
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
        case .bundled(let pythonURL, _):
            return ImportCommand(
                id: id,
                title: title,
                executable: pythonURL.path,
                arguments: ["-m", module] + arguments,
                isOptional: isOptional
            )
        case .virtualEnvironment(let pythonURL):
            return ImportCommand(
                id: id,
                title: title,
                executable: pythonURL.path,
                arguments: ["-m", module] + arguments,
                isOptional: isOptional
            )
        case .uv(let uvURL):
            var uvArguments = ["run", "--project", analysisDir.path, "--frozen"]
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

    private func pipelineCommand(
        input: URL,
        dataDir: URL,
        snapshotID: UUID? = nil,
        musicLibrary: URL?,
        itunesCache: URL?,
        progressPath: String = "-"
    ) -> ImportCommand {
        var arguments = [
            "--input", input.standardizedFileURL.path,
            "--output-dir", dataDir.standardizedFileURL.path,
            "--progress-jsonl", progressPath
        ]
        if let snapshotID {
            arguments.append(contentsOf: ["--snapshot-id", snapshotID.uuidString])
        }
        if let musicLibrary {
            arguments.append(contentsOf: ["--music-library", musicLibrary.path])
        }
        if let itunesCache {
            arguments.append(contentsOf: ["--itunes-cache", itunesCache.path])
        }
        return makeCommand(
            id: "import",
            title: "Import listening history",
            module: "amstats.import_pipeline",
            arguments: arguments,
            requiresML: false,
            isOptional: false
        )
    }

    /// User-facing plan. The backend runs one single-process pipeline command;
    /// the explicit music-library snapshot is prepared by the caller before
    /// that command.
    func commands(
        input: URL,
        dataDir: URL,
        skipDiscovery: Bool = false,
        snapshotID: UUID? = nil,
        musicLibrary: URL? = nil,
        itunesCache: URL? = nil
    ) -> [ImportCommand] {
        [pipelineCommand(
            input: input,
            dataDir: dataDir,
            snapshotID: snapshotID,
            musicLibrary: musicLibrary,
            itunesCache: itunesCache
        )]
    }

    /// Runs the full unified pipeline synchronously on the calling thread.
    @discardableResult
    func runPipeline(
        input: URL,
        dataDir: URL,
        skipDiscovery: Bool = false,
        runner: any ImportProcessRunning,
        onProgress: (@Sendable (ImportProgress) -> Void)? = nil,
        onOutput: @escaping @Sendable (String) -> Void = { _ in },
        onEvent: (@Sendable (ImportProgressEvent) -> Void)? = nil
    ) throws -> URL {
        _ = skipDiscovery
        let fm = FileManager.default
        let inputURL = input.standardizedFileURL
        let dataURL = dataDir.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: inputURL.path, isDirectory: &isDirectory) else {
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
        let musicSnapshot = generation.directory.appendingPathComponent("music-library-temporary.json")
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
        let pipelineStart = Date()
        var lastEmittedTsMs = 0
        func nextTimestampMs() -> Int {
            let elapsed = max(0, Int(Date().timeIntervalSince(pipelineStart) * 1000))
            let monotonic = max(lastEmittedTsMs, elapsed)
            lastEmittedTsMs = monotonic
            return monotonic
        }
        var availableMusicSnapshot: URL?
        if let musicLibraryExport {
            if runner.isCancelled { throw ImportFailure.cancelled }
            onEvent?(.phase(
                tsMs: nextTimestampMs(),
                phase: .prepare,
                status: .active,
                headline: "Preparing your import",
                detail: "Reading local Music library metadata."
            ))
            onEvent?(.stage(tsMs: nextTimestampMs(), stage: "music_library", phase: .prepare, status: .started))
            let musicStart = Date()
            do {
                try musicLibraryExport(musicSnapshot)
                availableMusicSnapshot = musicSnapshot
                let durationMs = max(0, Int(Date().timeIntervalSince(musicStart) * 1000))
                onEvent?(.stage(
                    tsMs: nextTimestampMs(),
                    stage: "music_library",
                    phase: .prepare,
                    status: .done,
                    durationMs: durationMs
                ))
                onOutput("Music library metadata available for artist matching.")
            } catch {
                try removeTemporaryFile(musicSnapshot)
                let durationMs = max(0, Int(Date().timeIntervalSince(musicStart) * 1000))
                onEvent?(.stage(
                    tsMs: nextTimestampMs(),
                    stage: "music_library",
                    phase: .prepare,
                    status: .skipped,
                    durationMs: durationMs,
                    reasonCode: .missingOptionalFile
                ))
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
        let environment = processEnvironment
        if exportPlaylistArtwork {
            if runner.isCancelled { throw ImportFailure.cancelled }
            let optionalArtworkJobs: [(id: String, title: String, module: String, subdirectory: String?, skipNote: String)] = [
                ("library_artwork", "Extract local album artwork", "amstats.artwork.library_artwork", nil, "Local album artwork unavailable; continuing import."),
                ("playlist_artwork", "Extract playlist covers", "amstats.artwork.playlist_artwork", "playlists", "Playlist covers unavailable; continuing import."),
                ("artist_artwork", "Extract artist portraits", "amstats.artwork.artist_artwork", "artists", "Artist portraits unavailable; continuing import.")
            ]
            for job in optionalArtworkJobs {
                if runner.isCancelled { throw ImportFailure.cancelled }
                let artworkRoot = dataURL.appendingPathComponent("artwork", isDirectory: true)
                let outputDir = job.subdirectory.map { artworkRoot.appendingPathComponent($0, isDirectory: true) } ?? artworkRoot
                let artworkCommand = makeCommand(
                    id: job.id,
                    title: job.title,
                    module: job.module,
                    arguments: ["--output-dir", outputDir.path],
                    requiresML: false,
                    isOptional: true
                )
                onEvent?(.stage(tsMs: nextTimestampMs(), stage: job.id, phase: .prepare, status: .started))
                let artworkStart = Date()
                do {
                    let artworkExit = try runner.run(artworkCommand, environment: environment) { line in
                        onOutput(line)
                    }
                    if runner.isCancelled { throw ImportFailure.cancelled }
                    let durationMs = max(0, Int(Date().timeIntervalSince(artworkStart) * 1000))
                    if artworkExit == 0 {
                        onEvent?(.stage(
                            tsMs: nextTimestampMs(),
                            stage: job.id,
                            phase: .prepare,
                            status: .done,
                            durationMs: durationMs
                        ))
                    } else {
                        onEvent?(.stage(
                            tsMs: nextTimestampMs(),
                            stage: job.id,
                            phase: .prepare,
                            status: .skipped,
                            durationMs: durationMs,
                            reasonCode: .missingOptionalFile
                        ))
                        onOutput(job.skipNote)
                    }
                } catch let failure as ImportFailure where failure == .cancelled {
                    throw failure
                } catch {
                    let durationMs = max(0, Int(Date().timeIntervalSince(artworkStart) * 1000))
                    onEvent?(.stage(
                        tsMs: nextTimestampMs(),
                        stage: job.id,
                        phase: .prepare,
                        status: .skipped,
                        durationMs: durationMs,
                        reasonCode: .missingOptionalFile
                    ))
                    onOutput(job.skipNote)
                }
            }
        }
        let command = pipelineCommand(
            input: inputURL,
            dataDir: generation.directory,
            snapshotID: generation.id,
            musicLibrary: availableMusicSnapshot,
            itunesCache: availableITunesCache
        )
        if runner.isCancelled { throw ImportFailure.cancelled }
        let captured = CapturedLines()
        let translator = PipelineProgressTranslator(
            baseTimestampMs: nextTimestampMs(),
            onEvent: onEvent,
            onProgress: onProgress,
            onOutput: onOutput
        )
        let exitCode: Int32
        do {
            exitCode = try runner.run(command, environment: environment) { line in
                captured.append(line)
                translator.consume(line)
            }
        } catch let failure as ImportFailure {
            if failure == .cancelled { throw failure }
            throw failure
        }
        if runner.isCancelled { throw ImportFailure.cancelled }
        let result = translator.snapshot()
        if exitCode != 0 {
            if let error = result.error {
                throw ImportFailure.pipelineError(error)
            }
            throw ImportFailure.commandFailed(
                stepID: command.id,
                stepTitle: command.title,
                exitCode: exitCode,
                output: captured.snapshot()
            )
        }
        if let error = result.error {
            throw ImportFailure.pipelineError(error)
        }
        let database = generation.directory.appendingPathComponent("listening.duckdb")
        try SnapshotValidator.validateStaged(
            database: database,
            in: generation.directory,
            completedStages: result.completedStages,
            expectedSnapshotID: generation.id.uuidString
        )
        // Remove temporary inputs before publication; cleanup failure must not publish.
        try removeTemporaryFile(musicSnapshot)
        let dashboardURL = try generation.publish(
            successful: result.successful,
            cancelled: { runner.isCancelled }
        )
        published = true
        return dashboardURL
    }
}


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
