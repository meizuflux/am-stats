import Foundation

/// Resolved paths to the Python 3.13 runtime and `amstats` package bundled
/// inside a standalone `ListeningHistory.app`.
struct BundledRuntime: Equatable, Sendable {
    let pythonExecutable: URL
    let analysisDirectory: URL
    let amstatsPackage: URL
}

enum BundledRuntimeResolver {
    static func resolve(
        resourceURL: URL? = Bundle.main.resourceURL,
        fileManager: FileManager = .default
    ) -> BundledRuntime? {
        guard let resourceURL else {
            return nil
        }

        let standardizedResources = resourceURL.standardizedFileURL
        let binDirectory = standardizedResources
            .appendingPathComponent("python", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)

        guard let pythonExecutable = firstExecutableFile(
            named: ["python3", "python"],
            in: binDirectory,
            fileManager: fileManager
        ) else {
            return nil
        }

        let analysisDirectory = standardizedResources
            .appendingPathComponent("analysis", isDirectory: true)
        let amstatsPackage = analysisDirectory
            .appendingPathComponent("amstats", isDirectory: true)
        let initFile = amstatsPackage
            .appendingPathComponent("__init__.py", isDirectory: false)

        guard isRegularFile(at: initFile, fileManager: fileManager) else {
            return nil
        }

        return BundledRuntime(
            pythonExecutable: pythonExecutable,
            analysisDirectory: analysisDirectory,
            amstatsPackage: amstatsPackage
        )
    }

    private static func firstExecutableFile(
        named candidates: [String],
        in directory: URL,
        fileManager: FileManager
    ) -> URL? {
        for name in candidates {
            let candidate = directory.appendingPathComponent(name, isDirectory: false)
            if isRegularFile(at: candidate, fileManager: fileManager),
               fileManager.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func isRegularFile(at url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return false
        }
        return !isDirectory.boolValue
    }
}
