import AppKit
import XCTest
@testable import ListeningHistory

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
        try companions?(dir)
        return try generation.publish(successful: [], cancelled: { false })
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

    func testRejectsReplacedPointerAndDirectoryEvenWithIdenticalContents() throws {
        let dashboard = try publish()
        let pointer = root.appendingPathComponent("current.json")
        let before = try XCTUnwrap(controls.list().first)
        try Data(contentsOf: pointer).write(to: pointer, options: .atomic)
        XCTAssertThrowsError(try controls.moveToTrash(before) { _ in XCTFail() })
        let refreshed = try XCTUnwrap(controls.list().first)
        let folder = dashboard.deletingLastPathComponent()
        let copy = repo.appendingPathComponent("original")
        try fm.moveItem(at: folder, to: copy)
        try fm.copyItem(at: copy, to: folder)
        XCTAssertThrowsError(try controls.moveToTrash(refreshed) { _ in XCTFail() })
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

    func testRejectsLinkedRootAndLinkedPointer() throws {
        _ = try publish()
        let outside = repo.appendingPathComponent("outside")
        try fm.moveItem(at: root, to: outside)
        try fm.createSymbolicLink(at: root, withDestinationURL: outside)
        XCTAssertThrowsError(try controls.list())
        try fm.removeItem(at: root)
        try fm.moveItem(at: outside, to: root)
        let pointer = root.appendingPathComponent("current.json")
        try fm.moveItem(at: pointer, to: outside)
        try fm.createSymbolicLink(at: pointer, withDestinationURL: outside)
        XCTAssertThrowsError(try controls.list())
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
        let store = DashboardStore.load(path: dashboard.path)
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

    func testProductionCompanionsAndRemovalSuppressFlatDevFallback() throws {
        let dashboard = try publish { dir in
            try Data(#"{"schemaVersion":1,"mode":"reconciled-dashboard","endDate":"2024-03-15","conservation":{"preserved":true}}"#.utf8)
                .write(to: dir.appendingPathComponent("dashboard-report.json"))
            try Data("# Listening eras (private timeline)\n\nPrivate, aggregate-timeline report\n## Validation and extraction\n".utf8)
                .write(to: dir.appendingPathComponent("eras.md"))
        }
        let flat = root.appendingPathComponent("dashboard.json")
        try fm.copyItem(at: dashboard, to: flat)
        let configured = SnapshotDataControls(configured: root, opened: dashboard, recent: [])
        let item = try XCTUnwrap(configured.list().first)
        let opened = try XCTUnwrap(SnapshotDataControls.OpenDashboard(dashboard))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(configured.needsWelcome(defaults: defaults))
        try configured.moveToTrash(item) { try fm.moveItem(at: $0, to: repo.appendingPathComponent("fake-trash")) }
        XCTAssertTrue(configured.removed(item, opened: opened, defaults: defaults))
        XCTAssertTrue(configured.needsWelcome(defaults: defaults))
        XCTAssertTrue(fm.fileExists(atPath: flat.path))
        _ = try publish()
        XCTAssertFalse(configured.needsWelcome(defaults: defaults))
    }

    func testManifestV3CoreGenerationInventoryAndCompanionValidation() throws {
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
        try Data("synthetic-core-database".utf8).write(to: dir.appendingPathComponent("listening.duckdb"))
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

        // Companion dashboard-report.json is validated even without eras.md.
        try Data(#"{"schemaVersion":1,"mode":"reconciled-dashboard","endDate":"2024-03-15","conservation":{"preserved":false}}"#.utf8)
            .write(to: dir.appendingPathComponent("dashboard-report.json"))
        XCTAssertTrue(try controls.list().isEmpty)
        XCTAssertThrowsError(try controls.verifiedURL(item))
    }

    func testListAcceptsSameSizeTamperButVerifiedActionsCheckIntegrity() throws {
        let dashboard = try publish()
        let directory = dashboard.deletingLastPathComponent()
        let daysURL = directory.appendingPathComponent("days.json")
        let original = try Data(contentsOf: daysURL)
        try Data(repeating: 32, count: original.count).write(to: daysURL)

        // Normal listing uses cheap structure/size validation and still shows the item.
        let item = try XCTUnwrap(controls.list().first)
        XCTAssertTrue(item.active)
        // Reveal/destructive boundaries explicitly verify content digests.
        XCTAssertThrowsError(try controls.verifiedURL(item))
        XCTAssertThrowsError(try controls.moveToTrash(item) { _ in
            XCTFail("Tampered generation must not be moved to Trash")
        })
        XCTAssertTrue(fm.fileExists(atPath: directory.path))

        try original.write(to: daysURL)
        let restored = try XCTUnwrap(controls.list().first)
        XCTAssertEqual(try controls.verifiedURL(restored).standardizedFileURL.path, directory.standardizedFileURL.path)
    }

    func testRejectsUnexpectedCompanionContents() throws {
        _ = try publish { dir in
            try Data("{}".utf8).write(to: dir.appendingPathComponent("dashboard-report.json"))
            try Data("unrelated".utf8).write(to: dir.appendingPathComponent("eras.md"))
        }
        XCTAssertTrue(try controls.list().isEmpty)
    }

    func testExternalSnapshotCannotSelectItsOwnManagedRoot() throws {
        let dashboard = try publish()
        let other = repo.appendingPathComponent("other")
        let configured = SnapshotDataControls(configured: other, opened: dashboard, recent: [])
        XCTAssertEqual(configured.root.path, other.path)
        XCTAssertThrowsError(try configured.list())
    }

    func testRefusesLegacyExtraContentAndSymlink() throws {
        let current = try publish()
        try Data().write(to: root.appendingPathComponent("dashboard.json"))
        let item = try XCTUnwrap(controls.list().first)
        XCTAssertFalse(item.removable)
        XCTAssertThrowsError(try controls.moveToTrash(item) { _ in XCTFail() })
        let extra = current.deletingLastPathComponent().appendingPathComponent("other")
        try Data().write(to: extra)
        XCTAssertTrue(try controls.list().isEmpty)
        try fm.removeItem(at: extra)
        try fm.moveItem(at: current, to: extra)
        let outside = repo.appendingPathComponent("outside")
        try fm.moveItem(at: extra, to: outside)
        try fm.createSymbolicLink(at: current, withDestinationURL: outside)
        XCTAssertTrue(try controls.list().isEmpty)
    }

    func testMoveAllToTrashVerifiesAllAndRemovesInactiveBeforeActive() throws {
        let first = try publish()
        let second = try publish()
        let active = try publish()
        let items = try controls.list()
        XCTAssertEqual(items.count, 3)

        // If any item is stale (e.g., extra pointer write), nothing is trashed.
        let pointer = root.appendingPathComponent("current.json")
        try Data(contentsOf: pointer).write(to: pointer, options: .atomic)
        XCTAssertThrowsError(try controls.moveAllToTrash(items) { _ in XCTFail("Should abort before trashing") })
        XCTAssertTrue(fm.fileExists(atPath: first.path))
        XCTAssertTrue(fm.fileExists(atPath: second.path))
        XCTAssertTrue(fm.fileExists(atPath: active.path))

        // Refresh list; fail while trashing the active item -> rollback preserves current.json.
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
