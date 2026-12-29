import AppKit
import DuckDB
import XCTest
@testable import ListeningHistory


private func writeControlsDatabase(to url: URL) throws {
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let db = try Database(store: .file(at: url))
    let con = try db.connect()
    try con.execute("""
        CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL);
        INSERT INTO metadata VALUES ('schema_version', '1');
        CREATE TABLE activity_duration (local_date VARCHAR, duration_ms BIGINT);
        CREATE TABLE daily_song_plays (local_date VARCHAR, plays BIGINT);
        """)
    try con.execute("CHECKPOINT")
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

    private func publish(input: URL? = nil, companions: ((URL) throws -> Void)? = nil) throws -> URL {
        let generation = try SnapshotGeneration(root: root, input: input ?? repo)
        let dir = generation.directory
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        try fm.copyItem(at: fixture, to: dir.appendingPathComponent("dashboard.json"))
        for (name, key) in ["replay": "periods", "statistics": "periods", "songs": "songs",
                            "song_behavior": "songs", "insights": "insights"] {
            try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "through": "2025-01-01", key: []] as [String: Any])
                .write(to: dir.appendingPathComponent(name + ".json"))
        }
        try Data(#"{"schemaVersion":1,"days":{}}"#.utf8).write(to: dir.appendingPathComponent("days.json"))
        try Data(#"{"schema_version":1,"primary":{}}"#.utf8).write(to: dir.appendingPathComponent("eras.json"))
        try writeControlsDatabase(to: dir.appendingPathComponent("listening.duckdb"))
        try companions?(dir)
        return try generation.publish(
            successful: ["replay", "insights", "statistics", "songs", "song_behavior", "eras"],
            cancelled: { false }
        )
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
        try writeControlsDatabase(to: flat)
        XCTAssertNil(controls.reimportSource(opened: flat, recent: [matchingRecent], fallback: original))

        // Deleting the original folder returns nil instead of substituting another export.
        try fm.removeItem(at: original)
        XCTAssertNil(controls.reimportSource(opened: dashboard, recent: [otherRecent, matchingRecent], fallback: other))
    }

    func testManifestV3CoreGenerationInventoryAndExtraSiblings() throws {
        let generation = try SnapshotGeneration(root: root, input: repo)
        let dir = generation.directory
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/synthetic_snapshot.json")
        try fm.copyItem(at: fixture, to: dir.appendingPathComponent("dashboard.json"))
        try Data(#"{"schemaVersion":1,"days":{}}"#.utf8).write(to: dir.appendingPathComponent("days.json"))
        try Data(#"{"schemaVersion":1,"through":"2024-03-15","songs":[]}"#.utf8)
            .write(to: dir.appendingPathComponent("songs.json"))
        try Data(#"{"schemaVersion":1,"throughDate":"2024-03-15","summary":{"tracks":0}}"#.utf8)
            .write(to: dir.appendingPathComponent("library_insights.json"))
        try writeControlsDatabase(to: dir.appendingPathComponent("listening.duckdb"))
        try Data(#"{"schemaVersion":1,"mode":"reconciled-dashboard","endDate":"2024-03-15","conservation":{"preserved":true}}"#.utf8)
            .write(to: dir.appendingPathComponent("dashboard-report.json"))
        let dashboard = try generation.publish(
            successful: ["dashboard", "days", "songs", "library_insights"],
            cancelled: { false }
        )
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
}
