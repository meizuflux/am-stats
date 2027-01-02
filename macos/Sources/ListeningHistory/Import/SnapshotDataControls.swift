import Darwin
import Foundation

struct SnapshotDataControls: Sendable {
    enum Failure: Error { case unsafe, busy, rollback }
    struct Item: Identifiable, Equatable, Sendable {
        let id: UUID
        let date: Date
        let bytes: Int64
        let active: Bool
        fileprivate let sourcePath: String
    }

    struct OpenDashboard {
        private let path: String

        init?(_ url: URL) {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard FileManager.default.fileExists(atPath: resolved.path) else { return nil }
            path = resolved.path
        }

        func belongs(to item: Item) -> Bool {
            item.sourcePath == path
        }
    }
    private struct Pointer: Codable { let id: UUID }
    private struct Header: Decodable {
        struct Database: Decodable { let through: String? }
        let id: UUID
        let version: Int
        let generatedAt: Date
        let source: Data
        let database: Database?
    }
    let root: URL

    // Only configured destinations and previously published app imports confer
    // authority. Opening a JSON file never grants access to its parent.
    init(configured: URL, opened: URL?, recent: [RecentSource]) {
        if let folder = opened?.resolvingSymlinksInPath().deletingLastPathComponent(),
           SnapshotResolver.isGeneration(folder),
           recent.contains(where: { $0.kind == .exportFolder && $0.dataDir == folder.path }) {
            root = folder.deletingLastPathComponent().deletingLastPathComponent()
        } else {
            root = configured
        }
    }

    func suggestedSource(opened: URL?, recent: [RecentSource], fallback: URL?) -> URL? {
        let folder = opened?.resolvingSymlinksInPath().deletingLastPathComponent()
        let candidates = recent.filter { $0.kind == .exportFolder }
        let pinned = candidates.first { $0.dataDir == folder?.path }?.url
        return ([pinned].compactMap { $0 } + candidates.map(\.url) + [fallback].compactMap { $0 })
            .first { ExportFolderInspector.looksLikeAppleMusicExport($0) }
    }

    private func manifestSource(for opened: URL?) -> String? {
        guard let folder = opened?.resolvingSymlinksInPath().deletingLastPathComponent(),
              SnapshotResolver.isGeneration(folder) else { return nil }
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Header.self, from: data),
              manifest.version == SnapshotFormat.version,
              manifest.source.count == 32 else { return nil }
        return manifest.source.base64EncodedString()
    }

    /// Fast provenance + existence check (never spawns `unzip`). Callers can
    /// inspect the returned URLs once off the main thread.
    func reimportCandidateSources(opened: URL?, recent: [RecentSource], fallback: URL?) -> [URL]? {
        guard let expectedSource = manifestSource(for: opened) else { return nil }
        let folder = opened?.resolvingSymlinksInPath().deletingLastPathComponent()
        let candidates = recent.filter { $0.kind == .exportFolder }
        let pinned = candidates.filter { $0.dataDir == folder?.path }.map(\.urls)
        let pool: [[URL]] = pinned + candidates.map(\.urls) + [fallback].compactMap { $0 }.map { [$0] }
        var seen = Set<String>()
        for candidate in pool where !candidate.isEmpty {
            let key = candidate
                .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
                .sorted()
                .joined(separator: "\0")
            guard seen.insert(key).inserted else { continue }
            guard SnapshotFormat.identity(candidate) == expectedSource,
                  candidate.allSatisfy({ fm.fileExists(atPath: $0.path) }) else { continue }
            return candidate
        }
        return nil
    }

    func reimportSources(opened: URL?, recent: [RecentSource], fallback: URL?) -> [URL]? {
        guard let candidate = reimportCandidateSources(opened: opened, recent: recent, fallback: fallback),
              ExportFolderInspector.inspectSelection(candidate)?.inspection.isValid == true else { return nil }
        return candidate
    }

    func reimportSource(opened: URL?, recent: [RecentSource], fallback: URL?) -> URL? {
        guard let sources = reimportSources(opened: opened, recent: recent, fallback: fallback),
              sources.count == 1 else { return nil }
        return sources[0]
    }

    func reimport(selection: URL?, start: (URL, URL) -> Void) {
        guard let selection else { return }
        // Never use openRecentSource or the launch-time reuse path here.
        start(selection, root)
    }

    private var welcomeKey: String { "amstats.removedCurrent." + root.resolvingSymlinksInPath().path }
    func needsWelcome(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: welcomeKey) && !fm.fileExists(atPath: pointer.path)
    }

    func removed(_ item: Item, opened: OpenDashboard?, defaults: UserDefaults = .standard) -> Bool {
        ListeningDatabase.invalidateReadOnlyCache()
        Task { await CalendarDayTimelineCache.shared.clear() }
        if item.active { defaults.set(true, forKey: welcomeKey) }
        return opened?.belongs(to: item) == true
    }
    private var snapshots: URL { root.appendingPathComponent("snapshots", isDirectory: true) }
    private var pointer: URL { root.appendingPathComponent("current.json") }
    private var fm: FileManager { .default }

    init(repository: URL) {
        root = repository.appendingPathComponent("analysis/local", isDirectory: true)
    }

    static func exclusive<T>(_ directory: URL, perform: () throws -> T) throws -> T {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unsafe }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        return try perform()
    }

    static func importing<T>(_ directory: URL, perform: (URL) throws -> T) throws -> T {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let destination = directory.resolvingSymlinksInPath().standardizedFileURL
        do { return try exclusive(destination) { try perform(destination) } }
        catch is Failure { throw ImportFailure.validationFailed("Data folder unavailable or busy.") }
    }

    // Resolve reads before acquiring a writer lock, honoring explicit snapshots,
    // --no-generate, existing valid generations, and forced rebuilds.
    static func headless(
        options: LaunchOptions, force: Bool, repository: URL?, cwd: URL,
        hasBundledRuntime: Bool = BundledRuntimeResolver.resolve() != nil,
        run: (URL, URL) throws -> URL
    ) throws -> URL {
        let forced = force || options.generate || options.importOnly
        if let path = options.snapshotPath, options.inputPath == nil || options.noGenerate || !forced {
            return SnapshotPreparer.resolveSnapshotPath(path, repoRoot: repository, cwd: cwd)
        }
        let root = try SnapshotPreparer.resolveDataDirectory(options.dataDir, repoRoot: repository, cwd: cwd)
        let raw = options.inputPath ?? (options.generate || options.importOnly ? "temp" : nil)
        guard let raw else { return try SnapshotGeneration.current(in: root) }
        let input = SnapshotPreparer.resolveInputPath(raw, repoRoot: repository, cwd: cwd)
        if options.noGenerate { return try SnapshotGeneration.current(in: root, matching: input) }
        if !forced, let current = try? SnapshotGeneration.current(in: root, matching: input),
           SnapshotValidator.isValid(current) { return current }
        guard repository != nil || hasBundledRuntime else {
            throw ImportFailure.invalidConfiguration("Could not locate the am-stats repository. Set AM_STATS_ROOT.")
        }
        guard ExportFolderInspector.looksLikeAppleMusicExport(input) else {
            throw ImportFailure.invalidExport(input.path)
        }
        return try run(input, root)
    }

    private func isRegularFile(_ url: URL) -> Bool {
        guard let type = (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeRegular
    }

    private func isDirectory(_ url: URL) -> Bool {
        guard let type = (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeDirectory
    }

    private func context() throws -> UUID? {
        guard root.isFileURL,
              root.path == root.resolvingSymlinksInPath().standardizedFileURL.path,
              isDirectory(root), isDirectory(snapshots) else { throw Failure.unsafe }
        let names = try fm.contentsOfDirectory(atPath: root.path)
        guard fm.fileExists(atPath: pointer.path) else {
            guard !names.contains(where: { $0.lowercased() == "current.json" }) else { throw Failure.unsafe }
            return nil
        }
        guard isRegularFile(pointer) else { throw Failure.unsafe }
        let data = try Data(contentsOf: pointer)
        let value = try JSONDecoder().decode(Pointer.self, from: data)
        return value.id
    }

    private func directory(_ id: UUID) -> URL {
        snapshots.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func inspect(_ id: UUID, activeID: UUID?) throws -> Item {
        let folder = directory(id)
        guard isDirectory(folder) else { throw Failure.unsafe }
        let manifestURL = folder.appendingPathComponent("manifest.json")
        let databaseURL = folder.appendingPathComponent(ListeningDatabaseLocation.fileName)
        guard isRegularFile(manifestURL), isRegularFile(databaseURL) else { throw Failure.unsafe }
        let names = try fm.contentsOfDirectory(atPath: folder.path)
        var bytes: Int64 = 0
        for name in names {
            let child = folder.appendingPathComponent(name)
            if let size = (try? fm.attributesOfItem(atPath: child.path))?[.size] as? Int {
                bytes += Int64(size)
            }
        }
        let manifest = try JSONDecoder().decode(Header.self, from: Data(contentsOf: manifestURL))
        guard manifest.version == 3, manifest.id == id,
              manifest.source.count == 32, manifest.database != nil else { throw Failure.unsafe }
        let verified = try SnapshotGeneration.checkedDashboard(in: folder, matching: nil)
        let active = activeID == id
        return Item(id: id, date: manifest.generatedAt, bytes: bytes, active: active,
                    sourcePath: verified.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    func list() throws -> [Item] {
        let activeID = try context()
        return try fm.contentsOfDirectory(atPath: snapshots.path).compactMap { name -> Item? in
            guard let id = UUID(uuidString: name), id.uuidString == name else { return nil }
            return try? inspect(id, activeID: activeID)
        }.sorted { $0.date > $1.date }
    }

    func verifiedURL(_ item: Item) throws -> URL {
        guard try inspect(item.id, activeID: context()) == item else { throw Failure.unsafe }
        return directory(item.id)
    }

    func moveToTrash(_ item: Item, trash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        try Self.exclusive(root) {
            let target = try verifiedURL(item)
            // A sibling backup keeps the generation unchanged for Finder Put Back.
            // Exclusive rename never overwrites a newly published pointer.
            let saved = root.appendingPathComponent(".current-\(UUID().uuidString).json")
            if item.active {
                guard renamex_np(pointer.path, saved.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw Failure.unsafe
                }
            }
            do { try trash(target) }
            catch {
                if item.active, renamex_np(saved.path, pointer.path, UInt32(RENAME_EXCL)) != 0 {
                    // Leave the recovery file in place and the generation valid.
                    throw Failure.rollback
                }
                throw error
            }
            // Only discard the detached pointer metadata, never snapshot data.
            if item.active { _ = unlink(saved.path) }
            SnapshotResolver.invalidateValidationCache()
        }
    }

    func moveAllToTrash(_ items: [Item], trash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        guard !items.isEmpty else { return }
        // Deduplicate while preserving order so the same generation is never trashed twice.
        var seen = Set<UUID>()
        let unique = items.filter { seen.insert($0.id).inserted }
        try Self.exclusive(root) {
            // Verify every target up front so a stale or unsafe entry aborts before anything is trashed.
            let state = try context()
            var targets: [(Item, URL)] = []
            targets.reserveCapacity(unique.count)
            for item in unique {
                guard try inspect(item.id, activeID: state) == item else { throw Failure.unsafe }
                targets.append((item, directory(item.id)))
            }
            // Remove inactive snapshots first so current.json stays intact if an early trash fails.
            let inactive = targets.filter { !$0.0.active }
            let active = targets.filter(\.0.active)
            var trashedAny = false
            defer {
                if trashedAny {
                    SnapshotResolver.invalidateValidationCache()
                }
            }
            for (_, url) in inactive {
                try trash(url)
                trashedAny = true
            }
            for (_, url) in active {
                let saved = root.appendingPathComponent(".current-\(UUID().uuidString).json")
                guard renamex_np(pointer.path, saved.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw Failure.unsafe
                }
                do {
                    try trash(url)
                    trashedAny = true
                } catch {
                    if renamex_np(saved.path, pointer.path, UInt32(RENAME_EXCL)) != 0 {
                        throw Failure.rollback
                    }
                    throw error
                }
                _ = unlink(saved.path)
            }
        }
    }
}
