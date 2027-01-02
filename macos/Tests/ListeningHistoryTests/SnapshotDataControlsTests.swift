import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory


private func writeControlsDatabase(to url: URL, snapshotID: String) throws {
    try DuckDBTestFixture.copyEmptyTemplate(to: url, includeViews: true)
    let idSQL = DuckDBTestFixture.sqlString(snapshotID)
    try DuckDBTestFixture.executeSQL("""
        INSERT INTO metadata VALUES
            ('schema_version', '2'),
            ('snapshot_id', \(idSQL)),
            ('resolver_version', '1'),
            ('normalization_version', '1');
        INSERT INTO sources VALUES
            (1, 'activity', 0, 'missing', 'utc_local', NULL, NULL, NULL),
            (2, 'daily', 0, 'missing', 'source_day', NULL, NULL, NULL),
            (3, 'library', 0, 'available', 'snapshot', NULL, NULL, NULL);
        """, on: url)
}

final class SnapshotDataControlsTests: XCTestCase {
    private let fm = FileManager.default
    private let repo = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
    private var root: URL { repo.appendingPathComponent("analysis/local") }
    private var controls: SnapshotDataControls { .init(repository: repo) }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: repo.path) { try fm.removeItem(at: repo) }
    }

    private func publish(
        input: URL? = nil,
        additionalInputs: [URL] = [],
        companions: ((URL) throws -> Void)? = nil
    ) throws -> URL {
        let generation = try SnapshotGeneration(root: root, input: input ?? repo, additionalInputs: additionalInputs)
        let dir = generation.directory
        for (name, key) in ["replay": "periods", "statistics": "periods",
                            "song_behavior": "songs", "insights": "insights"] {
            let version = name == "song_behavior" ? 2 : 1
            try JSONSerialization.data(withJSONObject: ["schemaVersion": version, "through": "2025-01-01", key: []] as [String: Any])
                .write(to: dir.appendingPathComponent(name + ".json"))
        }
        try Data(#"{"schema_version":1,"primary":{}}"#.utf8).write(to: dir.appendingPathComponent("eras.json"))
        try writeControlsDatabase(to: dir.appendingPathComponent("listening.duckdb"), snapshotID: generation.id.uuidString)
        try companions?(dir)
        return try generation.publish(cancelled: { false })
    }

    func testRollbackAndActiveRemovalPreserveEarlierImport() throws {
        let previous = try publish()
        let current = try publish()
        let items = try controls.list()
        XCTAssertEqual(items.count, 2)
        let item = try XCTUnwrap(items.first(where: \.active))
        XCTAssertGreaterThan(item.bytes, 0)
        XCTAssertThrowsError(try controls.moveToTrash(item) { _ in
            XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("current.json").path))
            throw CocoaError(.fileWriteUnknown)
        })
        XCTAssertEqual(try SnapshotGeneration.current(in: root).path, current.path)
        let refreshed = try XCTUnwrap(controls.list().first(where: \.active))
        try controls.moveToTrash(refreshed) { try fm.moveItem(at: $0, to: repo.appendingPathComponent("fake-trash")) }
        XCTAssertFalse(fm.fileExists(atPath: current.path))
        XCTAssertTrue(fm.fileExists(atPath: previous.path))
        XCTAssertEqual(try controls.list().map(\.active), [false])
    }

    func testBusyStalePointerAndInactiveRemoval() throws {
        let first = try publish()
        let item = try XCTUnwrap(controls.list().first)
        try SnapshotDataControls.importing(root) { _ in
            XCTAssertThrowsError(try controls.moveToTrash(item) { _ in XCTFail() })
        }
        let current = try publish()
        XCTAssertThrowsError(try controls.moveToTrash(item) { _ in XCTFail() })
        let inactive = try XCTUnwrap(controls.list().first { !$0.active })
        try controls.moveToTrash(inactive) { try fm.moveItem(at: $0, to: repo.appendingPathComponent("fake-trash")) }
        XCTAssertFalse(fm.fileExists(atPath: first.path))
        XCTAssertEqual(try SnapshotGeneration.current(in: root).path, current.path)
    }

    func testPutBackAndDashboardIdentityThroughAliases() throws {
        let previous = try publish()
        let dashboard = try publish()
        let folder = dashboard.deletingLastPathComponent()
        let rootAlias = repo.appendingPathComponent("linked-root")
        try fm.createSymbolicLink(at: rootAlias, withDestinationURL: root)
        let fileAlias = repo.appendingPathComponent("linked-dashboard.json")
        try fm.createSymbolicLink(at: fileAlias, withDestinationURL: dashboard)
        let viaRoot = try SnapshotGeneration.current(in: rootAlias)
        let opened = try [viaRoot, fileAlias, dashboard].map { try XCTUnwrap(SnapshotDataControls.OpenDashboard($0)) }
        let other = try XCTUnwrap(SnapshotDataControls.OpenDashboard(previous))
        let item = try XCTUnwrap(controls.list().first(where: \.active))
        let trash = repo.appendingPathComponent("fake-trash")
        let original = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        try controls.moveToTrash(item) { try fm.moveItem(at: $0, to: trash) }
        XCTAssertTrue(opened.allSatisfy { $0.belongs(to: item) })
        XCTAssertFalse(other.belongs(to: item))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path).sorted(), original)
        try fm.moveItem(at: trash, to: folder)
        let restored = try XCTUnwrap(controls.list().first { $0.id == item.id })
        XCTAssertFalse(restored.active)
        XCTAssertTrue(try XCTUnwrap(SnapshotDataControls.OpenDashboard(dashboard)).belongs(to: restored))
    }

    func testRollbackConflictPreservesBothPointersAndValidInventory() throws {
        _ = try publish()
        let pointer = root.appendingPathComponent("current.json")
        let original = try Data(contentsOf: pointer)
        let item = try XCTUnwrap(controls.list().first)
        var replacement = Data()
        XCTAssertThrowsError(try controls.moveToTrash(item) { _ in
            _ = try publish()
            replacement = try Data(contentsOf: pointer)
            throw CocoaError(.fileWriteUnknown)
        }) { error in
            guard case SnapshotDataControls.Failure.rollback = error else { return XCTFail() }
        }
        XCTAssertEqual(try Data(contentsOf: pointer), replacement)
        let backup = try XCTUnwrap(fm.contentsOfDirectory(atPath: root.path).first { $0.hasPrefix(".current-") })
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(backup)), original)
        XCTAssertEqual(try controls.list().count, 2)
        XCTAssertTrue(try controls.list().contains { $0.id == item.id && !$0.active })
    }

    func testImportThroughAliasLocksCanonicalDestination() throws {
        _ = try publish()
        let alias = repo.appendingPathComponent("destination")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        let item = try XCTUnwrap(controls.list().first)
        try SnapshotDataControls.importing(alias) { destination in
            XCTAssertEqual(destination.path, root.path)
            XCTAssertThrowsError(try controls.moveToTrash(item) { _ in XCTFail() })
        }
    }

    func testReadOnlyHeadlessChoicesNeverEnterImport() throws {
        let dashboard = try publish()
        let unused = repo.appendingPathComponent("unused")
        func read(_ flags: [String], force: Bool = false) throws -> URL {
            let options = LaunchOptions(args: ["app"] + flags)
            XCTAssertNil(options.parseError)
            return try SnapshotDataControls.headless(options: options, force: force, repository: repo, cwd: repo) { _, _ in
                XCTFail("Read-only path entered import")
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let explicit = ["--snapshot", dashboard.path, "--data-dir", unused.path]
        XCTAssertEqual(try read(explicit + ["--input", repo.path]).path, dashboard.path)
        XCTAssertEqual(try read(explicit + ["--generate"], force: true).path, dashboard.path)
        XCTAssertFalse(fm.fileExists(atPath: unused.path))
        try SnapshotDataControls.exclusive(root) {
            XCTAssertEqual(try read(["--input", repo.path]).path, dashboard.path)
            XCTAssertEqual(try read(["--no-generate"]).path, dashboard.path)
            XCTAssertEqual(try read([]).path, dashboard.path)
        }
    }

    func testHeadlessImportForcedInvalidExportAndBundledRuntime() throws {
        let export = repo.appendingPathComponent("valid-export", isDirectory: true)
        try fm.createDirectory(at: export, withIntermediateDirectories: true)
        for name in [ExportFolderInspector.playActivityCSVName, ExportFolderInspector.tracksArchiveName] {
            try Data().write(to: export.appendingPathComponent(name))
        }
        let existing = try publish(input: export)
        let empty = repo.appendingPathComponent("empty-export", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)

        // Forced --generate runs even when a valid snapshot for the same input exists.
        var runs = 0
        let regenerated = try SnapshotDataControls.headless(
            options: LaunchOptions(args: ["app", "--input", export.path, "--data-dir", root.path, "--generate"]),
            force: false, repository: repo, cwd: repo
        ) { input, destination in
            runs += 1
            XCTAssertEqual(input.standardizedFileURL.path, export.standardizedFileURL.path)
            XCTAssertEqual(destination.standardizedFileURL.path, root.standardizedFileURL.path)
            return try publish(input: input)
        }
        XCTAssertEqual(runs, 1)
        XCTAssertNotEqual(regenerated.path, existing.path)

        // Bundled runtime without a repository checkout is allowed when --data-dir is explicit.
        let bundledOut = try SnapshotDataControls.headless(
            options: LaunchOptions(args: ["app", "--input", export.path, "--data-dir", root.path, "--import-only"]),
            force: true, repository: nil, cwd: repo, hasBundledRuntime: true
        ) { input, _ in
            runs += 1
            return try publish(input: input)
        }
        XCTAssertEqual(runs, 2)
        XCTAssertTrue(fm.fileExists(atPath: bundledOut.path))

        // Invalid export folder throws invalidExport without invoking run.
        XCTAssertThrowsError(try SnapshotDataControls.headless(
            options: LaunchOptions(args: ["app", "--input", empty.path, "--data-dir", root.path, "--import-only"]),
            force: true, repository: repo, cwd: repo
        ) { _, _ in
            XCTFail("Invalid export should not invoke import")
            return existing
        }) { error in
            guard case .invalidExport = error as? ImportFailure else {
                return XCTFail("Expected invalidExport, got \(error)")
            }
        }
    }

    @MainActor
    func testDataActionsChooseFreshImportAndIgnoreCancel() throws {
        _ = NSApplication.shared
        let source = repo.appendingPathComponent("export")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        for name in [ExportFolderInspector.playActivityCSVName, ExportFolderInspector.tracksArchiveName] {
            try Data().write(to: source.appendingPathComponent(name))
        }
        let dashboard = try publish(input: source)
        XCTAssertEqual(try SnapshotGeneration.current(in: root, matching: source).path, dashboard.path)
        let recent = RecentSource(path: source.path, kind: .exportFolder,
                                  dataDir: dashboard.deletingLastPathComponent().path, date: Date())
        let alternate = SnapshotDataControls(configured: repo.appendingPathComponent("other"),
                                             opened: dashboard, recent: [recent])
        XCTAssertEqual(alternate.root.path, root.path)
        XCTAssertEqual(alternate.suggestedSource(opened: dashboard, recent: [recent], fallback: nil)?.path, source.path)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        let store = DashboardStore.load(path: fixture.path)
        let controller = SettingsWindowController(store: store)
        controller.selectSection(.data)
        controller.refresh(store: store, controls: alternate, opened: .init(dashboard))
        var selected: URL?
        var starts: [URL] = []
        controller.onReimport = {
            alternate.reimport(selection: selected) { input, destination in
                XCTAssertEqual(destination.path, self.root.path)
                starts.append(input)
            }
        }
        let view = controller.makeRootView()
        XCTAssertEqual(view.section, .data)
        view.actions.reimport()
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(try SnapshotGeneration.current(in: root).path, dashboard.path)
        selected = source
        view.actions.reimport()
        selected = repo
        view.actions.reimport()
        XCTAssertEqual(starts.map(\.path), [source.path, repo.path])
        XCTAssertTrue(controller.store === store)
    }

    func testReimportSourceMatchesOriginalExportOrFallsBackToNil() throws {
        func makeExport(_ name: String) throws -> URL {
            let url = repo.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            for file in [ExportFolderInspector.playActivityCSVName, ExportFolderInspector.tracksArchiveName] {
                try Data().write(to: url.appendingPathComponent(file))
            }
            return url
        }

        let original = try makeExport("export-original")
        let other = try makeExport("export-other")
        let dashboard = try publish(input: original)
        let matchingRecent = RecentSource(
            path: original.path, kind: .exportFolder,
            dataDir: dashboard.deletingLastPathComponent().path, date: Date()
        )
        let otherRecent = RecentSource(
            path: other.path, kind: .exportFolder,
            dataDir: nil, date: Date()
        )

        // Exact match wins even when another valid export is newer in recent or fallback.
        XCTAssertEqual(
            controls.reimportSource(opened: dashboard, recent: [otherRecent, matchingRecent], fallback: other)?.path,
            original.path
        )

        // Fallback URL matching manifest.source works when recent is empty.
        XCTAssertEqual(
            controls.reimportSource(opened: dashboard, recent: [], fallback: original)?.path,
            original.path
        )

        // Non-generation (flat) database never silently picks an unrelated folder.
        let flat = repo.appendingPathComponent("flat/listening.duckdb")
        try fm.createDirectory(at: flat.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeControlsDatabase(to: flat, snapshotID: UUID().uuidString)
        XCTAssertNil(controls.reimportSource(opened: flat, recent: [matchingRecent], fallback: original))

        // Deleting the original folder returns nil instead of substituting another export.
        try fm.removeItem(at: original)
        XCTAssertNil(controls.reimportSource(opened: dashboard, recent: [otherRecent, matchingRecent], fallback: other))
    }

    func testManifestV3GenerationInventoryAndExtraSiblings() throws {
        let generation = try SnapshotGeneration(root: root, input: repo)
        let dir = generation.directory
        try writeControlsDatabase(to: dir.appendingPathComponent("listening.duckdb"), snapshotID: generation.id.uuidString)
        let dashboard = try generation.publish(cancelled: { false })
        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        XCTAssertEqual(manifest["version"] as? Int, 3)
        let items = try controls.list()
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertTrue(item.active)
        XCTAssertGreaterThan(item.bytes, 0)
        XCTAssertEqual(try controls.verifiedURL(item).standardizedFileURL.path, dir.standardizedFileURL.path)
        XCTAssertEqual(try SnapshotGeneration.current(in: root).standardizedFileURL.path, dashboard.standardizedFileURL.path)

        try Data("{}".utf8).write(to: dir.appendingPathComponent("dashboard-report.json"))
        try Data("unrelated".utf8).write(to: dir.appendingPathComponent("eras.md"))
        try Data("debug".utf8).write(to: dir.appendingPathComponent("debug-note.txt"))
        XCTAssertEqual(try controls.list().count, 1)
    }

    func testExternalSnapshotCannotSelectItsOwnManagedRoot() throws {
        let dashboard = try publish()
        let other = repo.appendingPathComponent("other")
        let configured = SnapshotDataControls(configured: other, opened: dashboard, recent: [])
        XCTAssertEqual(configured.root.path, other.path)
        XCTAssertThrowsError(try configured.list())
    }

    func testMoveAllToTrashVerifiesAllAndRemovesInactiveBeforeActive() throws {
        _ = try publish()
        let second = try publish()
        let active = try publish()
        let items = try controls.list()
        XCTAssertEqual(items.count, 3)

        // Fail while trashing the active item -> rollback preserves current.json.
        let pointer = root.appendingPathComponent("current.json")
        let refreshed = try controls.list()
        let trashDir = repo.appendingPathComponent("trash-all-rollback")
        try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        var order: [String] = []
        XCTAssertThrowsError(try controls.moveAllToTrash(refreshed) { url in
            order.append(url.lastPathComponent)
            if url == active.deletingLastPathComponent() {
                XCTAssertFalse(fm.fileExists(atPath: pointer.path))
                throw CocoaError(.fileWriteUnknown)
            }
            try fm.moveItem(at: url, to: trashDir.appendingPathComponent(url.lastPathComponent))
        })
        XCTAssertEqual(order.last, active.deletingLastPathComponent().lastPathComponent)
        XCTAssertEqual(try SnapshotGeneration.current(in: root).path, active.path)
        XCTAssertEqual(try controls.list().count, 1)

        // Add another inactive snapshot and delete all (with duplicate entry to test dedup).
        let extra = try publish()
        let remaining = try controls.list()
        XCTAssertEqual(remaining.count, 2)
        let trashFinal = repo.appendingPathComponent("trash-all-final")
        try fm.createDirectory(at: trashFinal, withIntermediateDirectories: true)
        var finalOrder: [String] = []
        try controls.moveAllToTrash(remaining + remaining) { url in
            finalOrder.append(url.lastPathComponent)
            try fm.moveItem(at: url, to: trashFinal.appendingPathComponent(url.lastPathComponent))
        }
        XCTAssertEqual(finalOrder.count, 2)
        XCTAssertEqual(finalOrder.last, extra.deletingLastPathComponent().lastPathComponent)
        XCTAssertFalse(fm.fileExists(atPath: pointer.path))
        XCTAssertTrue(try controls.list().isEmpty)
    }

    func testReimportSourcesMatchesMultiPartZipExport() throws {
        func makeZip(_ name: String, member: String) throws -> URL {
            let staging = repo.appendingPathComponent("stage-\(name)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: staging.appendingPathComponent(member))
            let zipURL = repo.appendingPathComponent("\(name).zip")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            proc.currentDirectoryURL = staging
            proc.arguments = ["-q", zipURL.path, member]
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0)
            return zipURL
        }
        let partA = try makeZip("part-plays", member: ExportFolderInspector.playActivityCSVName)
        let partB = try makeZip("part-tracks", member: ExportFolderInspector.tracksArchiveName)
        let dashboard = try publish(input: partA, additionalInputs: [partB])
        let recent = RecentSource(
            path: partA.path,
            kind: .exportFolder,
            dataDir: dashboard.deletingLastPathComponent().path,
            additionalPaths: [partB.path],
            date: Date()
        )
        let resolved = try XCTUnwrap(controls.reimportSources(opened: dashboard, recent: [recent], fallback: nil))
        XCTAssertEqual(resolved.map(\.path), [partA.path, partB.path])
        XCTAssertEqual(
            controls.reimportCandidateSources(opened: dashboard, recent: [recent], fallback: nil)?.map(\.path),
            [partA.path, partB.path]
        )
        XCTAssertEqual(
            try SnapshotResolver.checkedDashboard(in: dashboard.deletingLastPathComponent(), matchingInputs: [partB, partA]).path,
            dashboard.path
        )

        // reimportCandidateSources checks provenance + existence without inspecting ZIP contents.
        try Data("not-a-zip".utf8).write(to: partB)
        XCTAssertEqual(
            controls.reimportCandidateSources(opened: dashboard, recent: [recent], fallback: nil)?.map(\.path),
            [partA.path, partB.path]
        )
        XCTAssertNil(controls.reimportSources(opened: dashboard, recent: [recent], fallback: nil))
    }
}
