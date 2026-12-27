import Darwin
import Foundation

struct SnapshotDataControls: Sendable {
    enum Failure: Error { case unsafe, busy, rollback }
    struct Item: Identifiable, Equatable, Sendable {
        let id: UUID
        let date: Date
        let bytes: Int64
        let active: Bool
        let removable: Bool
        fileprivate let stamps: [String: [Int64]]
    }

    // Record the opened file while aliases are still resolvable. An import's
    // current pointer is independent of which dashboard the user opened.
    struct OpenDashboard {
        private let device: Int64
        private let inode: Int64

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            device = Int64(info.st_dev)
            inode = Int64(bitPattern: info.st_ino)
        }

        func belongs(to item: Item) -> Bool {
            guard let file = item.stamps["file/dashboard.json"] else { return false }
            return file[1] == inode && file[2] == device
        }
    }
    private struct Pointer: Codable { let id: UUID }
    private struct Header: Decodable {
        struct Report: Decodable { let through: String? }
        let id: UUID
        let version: Int
        let generatedAt: Date
        let source: Data
        let reports: [String: Report]
        let database: Report?
    }
    let root: URL

    // Only configured destinations and previously published app imports confer
    // authority. Opening a JSON file never grants access to its parent.
    init(configured: URL, opened: URL?, recent: [RecentSource]) {
        if let folder = opened?.resolvingSymlinksInPath().deletingLastPathComponent(),
           SnapshotGeneration.isGeneration(folder),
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

    // Resolve reads before acquiring a writer lock. Keep the explicit snapshot
    // and cache precedence of SnapshotPreparer, including forced generation.
    static func headless(
        options: LaunchOptions, force: Bool, repository: URL?, cwd: URL,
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
        guard repository != nil else {
            throw ImportFailure.invalidConfiguration("Could not locate the am-stats repository. Set AM_STATS_ROOT.")
        }
        guard ExportFolderInspector.looksLikeAppleMusicExport(input) else {
            throw ImportFailure.invalidExport(input.path)
        }
        return try run(input, root)
    }

    private func stamp(_ url: URL, directory: Bool = false) throws -> [Int64] {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_uid == geteuid(),
              (s.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG),
              directory || s.st_nlink == 1, s.st_mode & 0o022 == 0 else { throw Failure.unsafe }
        return [Int64(s.st_size), Int64(bitPattern: s.st_ino), Int64(s.st_dev),
                Int64(s.st_ctimespec.tv_sec), Int64(s.st_ctimespec.tv_nsec),
                Int64(s.st_mtimespec.tv_sec), Int64(s.st_mtimespec.tv_nsec)]
    }

    private typealias Context = (UUID?, [String: [Int64]], Bool)
    private func context() throws -> Context {
        guard root.isFileURL, root.path == root.resolvingSymlinksInPath().standardizedFileURL.path,
              root.pathComponents.count > 4 else { throw Failure.unsafe }
        let base = try stamp(root, directory: true)
        let children = try stamp(snapshots, directory: true)
        guard base[2] == children[2] else { throw Failure.unsafe }
        var stamps = ["root": base, "snapshots": children]
        let names = try fm.contentsOfDirectory(atPath: root.path)
        // A regular flat dashboard can coexist with a managed import. Keep it
        // untouched and suppress automatic fallback after explicit removal.
        let flat = root.appendingPathComponent("dashboard.json")
        let legacy = names.contains { $0.lowercased() == "dashboard.json" }
            && ((try? stamp(flat).first) ?? 0) == 0
        guard names.contains("current.json") else {
            guard !names.contains(where: { $0.lowercased() == "current.json" }) else { throw Failure.unsafe }
            return (nil, stamps, legacy)
        }
        let file = try stamp(pointer)
        guard file[0] < 256 else { throw Failure.unsafe }
        stamps["pointer"] = file
        let data = try Data(contentsOf: pointer)
        let value = try JSONDecoder().decode(Pointer.self, from: data)
        guard try JSONEncoder().encode(value) == data else { throw Failure.unsafe }
        return (value.id, stamps, legacy)
    }

    private func directory(_ id: UUID) -> URL {
        snapshots.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func inspect(_ id: UUID, state: Context) throws -> Item {
        let folder = directory(id)
        var stamps = state.1
        let identity = try stamp(folder, directory: true)
        guard identity[2] == stamps["root"]?[2] else { throw Failure.unsafe }
        stamps["folder"] = identity
        let names = try fm.contentsOfDirectory(atPath: folder.path)
        guard names.contains("manifest.json"), names.count <= 15 else { throw Failure.unsafe }
        var bytes: Int64 = 0
        for name in names {
            let file = try stamp(folder.appendingPathComponent(name))
            stamps["file/" + name] = file
            bytes += file[0]
        }
        guard let size = stamps["file/manifest.json"]?.first, size < 65536 else { throw Failure.unsafe }
        let manifest = try JSONDecoder().decode(Header.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        guard (1...3).contains(manifest.version) else { throw Failure.unsafe }
        var expected = Set(manifest.reports.keys.map { $0 + ".json" })
        expected.insert("manifest.json")
        if manifest.database != nil { expected.insert("listening.duckdb") }
        guard manifest.version != 3 || manifest.database != nil else { throw Failure.unsafe }
        // Reconciliation and eras emit companion reports outside manifest report
        // entries. Accept only the paired production formats, never arbitrary
        // siblings. In manifest v3 dashboard-report.json is a standalone core
        // companion while eras.md appears only with optional eras.
        func publishedBeforeManifest(_ name: String) -> Bool {
            guard let publication = stamps["file/manifest.json"]?.suffix(2),
                  let modified = stamps["file/" + name]?.suffix(2) else { return false }
            return !publication.lexicographicallyPrecedes(modified)
        }
        if names.contains("dashboard-report.json") {
            guard publishedBeforeManifest("dashboard-report.json"),
                  let reportSize = stamps["file/dashboard-report.json"]?.first, reportSize < 4_194_304,
                  let report = try JSONSerialization.jsonObject(with: Data(contentsOf:
                    folder.appendingPathComponent("dashboard-report.json"))) as? [String: Any],
                  report["schemaVersion"] as? Int == 1, report["mode"] as? String == "reconciled-dashboard",
                  let conservation = report["conservation"] as? [String: Any],
                  conservation["preserved"] as? Bool == true,
                  let date = report["endDate"] as? String, date == manifest.reports["dashboard"]?.through, CivilDate.parseISO(date) != nil else {
                throw Failure.unsafe
            }
            expected.insert("dashboard-report.json")
        }
        if names.contains("eras.md") {
            guard publishedBeforeManifest("eras.md"),
                  let markdownSize = stamps["file/eras.md"]?.first, markdownSize < 16_777_216,
                  manifest.reports["eras"] != nil,
                  let markdown = String(data: try Data(contentsOf: folder.appendingPathComponent("eras.md")), encoding: .utf8),
                  markdown.hasPrefix("# Listening eras (private timeline)\n\nPrivate, aggregate-timeline report"),
                  markdown.contains("\n## Validation and extraction\n") else { throw Failure.unsafe }
            expected.insert("eras.md")
        }
        guard manifest.source.count == 32, manifest.id == id,
              expected == Set(names) else { throw Failure.unsafe }
        _ = try SnapshotGeneration.checkedDashboard(in: folder, matching: nil)
        let active = state.0 == id
        return Item(id: id, date: manifest.generatedAt, bytes: bytes, active: active,
                    removable: !active || !state.2, stamps: stamps)
    }

    func list() throws -> [Item] {
        let state = try context()
        return try fm.contentsOfDirectory(atPath: snapshots.path).compactMap { name -> Item? in
            guard let id = UUID(uuidString: name), id.uuidString == name else { return nil }
            return try? inspect(id, state: state)
        }.sorted { $0.date > $1.date }
    }

    func verifiedURL(_ item: Item) throws -> URL {
        guard try inspect(item.id, state: context()) == item else { throw Failure.unsafe }
        let folder = directory(item.id)
        // Listing/open validation stays cheap (manifest structure and exact sizes);
        // reveal and destructive actions explicitly re-verify content digests.
        try SnapshotGeneration.verifyIntegrity(in: folder, matching: nil)
        return folder
    }

    func moveToTrash(_ item: Item, trash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        guard item.removable else { throw Failure.unsafe }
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
            SnapshotGeneration.invalidateValidationCache()
        }
    }

    func moveAllToTrash(_ items: [Item], trash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        guard !items.isEmpty else { return }
        guard items.allSatisfy(\.removable) else { throw Failure.unsafe }
        // Deduplicate while preserving order so the same generation is never trashed twice.
        var seen = Set<UUID>()
        let unique = items.filter { seen.insert($0.id).inserted }
        try Self.exclusive(root) {
            // Verify every target up front so a stale or unsafe entry aborts before anything is trashed.
            let state = try context()
            var targets: [(Item, URL)] = []
            targets.reserveCapacity(unique.count)
            for item in unique {
                guard try inspect(item.id, state: state) == item else { throw Failure.unsafe }
                targets.append((item, directory(item.id)))
            }
            // Remove inactive snapshots first so current.json stays intact if an early trash fails.
            let inactive = targets.filter { !$0.0.active }
            let active = targets.filter(\.0.active)
            var trashedAny = false
            defer {
                if trashedAny {
                    SnapshotGeneration.invalidateValidationCache()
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
