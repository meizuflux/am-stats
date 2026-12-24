import AppKit
import XCTest
@testable import ListeningHistory

final class SettingsTests: XCTestCase {
    private var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("synthetic_snapshot.json")
    }

    @MainActor
    private func makeSettings(suite: String = UUID().uuidString) -> (AppSettings, UserDefaults, String) {
        let suiteName = "ListeningHistory.SettingsTests.\(suite)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (AppSettings(defaults: defaults), defaults, suiteName)
    }

    @MainActor
    private func cleanup(_ defaults: UserDefaults, suite: String) {
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: - Defaults

    @MainActor
    func testDefaults() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        XCTAssertEqual(settings.defaultRange, .days30)
        XCTAssertEqual(settings.defaultRange, AppSettings.fallbackDefaultRange)
        XCTAssertEqual(settings.reduceMotionPolicy, .followSystem)
        XCTAssertEqual(settings.reduceMotionPolicy, AppSettings.fallbackReduceMotionPolicy)
        XCTAssertFalse(settings.startWithSidebarCollapsed)
        XCTAssertNil(settings.replayReduceMotionOverride)
    }

    // MARK: - Persistence

    @MainActor
    func testPersistenceRoundTripInIsolatedSuite() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        settings.defaultRange = .days90
        settings.reduceMotionPolicy = .alwaysReduce
        settings.startWithSidebarCollapsed = true

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.defaultRange, .days90)
        XCTAssertEqual(reloaded.reduceMotionPolicy, .alwaysReduce)
        XCTAssertTrue(reloaded.startWithSidebarCollapsed)
        XCTAssertEqual(reloaded.replayReduceMotionOverride, true)

        // Standard defaults must remain untouched by the isolated suite.
        XCTAssertNil(UserDefaults.standard.object(forKey: AppSettings.Key.defaultRange))
    }

    @MainActor
    func testSettingsChangeNotificationPosted() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        let expectation = expectation(description: "appSettingsDidChange posted")
        let token = NotificationCenter.default.addObserver(
            forName: .appSettingsDidChange,
            object: settings,
            queue: .main
        ) { _ in
            expectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        settings.defaultRange = .allTime
        wait(for: [expectation], timeout: 1.0)
    }

    @MainActor
    func testResetToDefaults() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        settings.defaultRange = .days7
        settings.reduceMotionPolicy = .neverReduce
        settings.startWithSidebarCollapsed = true
        settings.resetToDefaults()

        XCTAssertEqual(settings.defaultRange, .days30)
        XCTAssertEqual(settings.reduceMotionPolicy, .followSystem)
        XCTAssertFalse(settings.startWithSidebarCollapsed)
        for key in AppSettings.Key.all {
            XCTAssertNil(defaults.object(forKey: key), "\(key) should be cleared")
        }
    }

    // MARK: - Invalid stored values

    @MainActor
    func testInvalidStoredValuesFallback() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        defaults.set(45, forKey: AppSettings.Key.defaultRange)
        defaults.set("bogus", forKey: AppSettings.Key.reduceMotionPolicy)
        defaults.set("maybe", forKey: AppSettings.Key.startWithSidebarCollapsed)

        XCTAssertEqual(settings.defaultRange, .days30)
        XCTAssertEqual(settings.reduceMotionPolicy, .followSystem)
        XCTAssertFalse(settings.startWithSidebarCollapsed)

        defaults.set("not-a-number", forKey: AppSettings.Key.defaultRange)
        XCTAssertEqual(settings.defaultRange, .days30)
    }

    // MARK: - Default range mapping

    @MainActor
    func testDefaultRangeMappingForEveryTimeRange() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        for range in TimeRange.allCases {
            settings.defaultRange = range
            XCTAssertEqual(settings.defaultRange, range)
            XCTAssertEqual(AppSettings(defaults: defaults).defaultRange, range)
        }
        XCTAssertEqual(TimeRange(rawValue: 0), .allTime)
        XCTAssertNil(TimeRange(rawValue: 12))
    }

    // MARK: - Reduce motion resolution

    func testReduceMotionPolicyResolution() {
        XCTAssertTrue(ReduceMotionPolicy.followSystem.shouldReduceMotion(systemSetting: true))
        XCTAssertFalse(ReduceMotionPolicy.followSystem.shouldReduceMotion(systemSetting: false))
        XCTAssertTrue(ReduceMotionPolicy.alwaysReduce.shouldReduceMotion(systemSetting: false))
        XCTAssertTrue(ReduceMotionPolicy.alwaysReduce.shouldReduceMotion(systemSetting: true))
        XCTAssertFalse(ReduceMotionPolicy.neverReduce.shouldReduceMotion(systemSetting: true))
        XCTAssertFalse(ReduceMotionPolicy.neverReduce.shouldReduceMotion(systemSetting: false))
    }

    @MainActor
    func testSettingsReduceMotionAndReplayOverride() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        settings.reduceMotionPolicy = .alwaysReduce
        XCTAssertTrue(settings.shouldReduceMotion(systemSetting: false))
        XCTAssertEqual(settings.replayReduceMotionOverride, true)

        settings.reduceMotionPolicy = .neverReduce
        XCTAssertFalse(settings.shouldReduceMotion(systemSetting: true))
        XCTAssertEqual(settings.replayReduceMotionOverride, false)

        settings.reduceMotionPolicy = .followSystem
        XCTAssertTrue(settings.shouldReduceMotion(systemSetting: true))
        XCTAssertFalse(settings.shouldReduceMotion(systemSetting: false))
        XCTAssertNil(settings.replayReduceMotionOverride)
    }

    // MARK: - Diagnostics

    @MainActor
    func testDiagnosticsContainsOnlyAggregateFields() {
        let store = DashboardStore.load(path: fixtureURL.path)
        XCTAssertNil(store.loadError)

        let summary = SettingsDiagnostics.summary(store: store, appVersion: "9.9", build: "42")
        XCTAssertTrue(summary.contains("App Version: 9.9 (42)"))
        XCTAssertTrue(summary.contains("Snapshot Schema: 1"))
        XCTAssertTrue(summary.contains("Snapshot Loaded: yes"))
        XCTAssertTrue(summary.contains("Aggregate Rows: 19"))
        XCTAssertTrue(summary.contains("Date Span: 2023-12-16 to 2024-03-15 (91 days)"))
        XCTAssertTrue(summary.contains("123 min"))
        XCTAssertTrue(summary.contains("7409000 ms"))

        let fixtureJSON = (try? String(contentsOf: fixtureURL, encoding: .utf8)) ?? ""
        let artists = ["Artist 01", "Artist 02", "Artist 03", "Artist 04"]
        let genres = ["Genre 01", "Genre 02", "Genre 03", "Genre 04"]
        XCTAssertTrue(fixtureJSON.contains("Artist 01"), "fixture should contain private values")
        XCTAssertTrue(fixtureJSON.contains("Genre 01"), "fixture should contain private values")
        for privateValue in artists + genres {
            XCTAssertFalse(summary.contains(privateValue), "diagnostics leaked \(privateValue)")
        }
        XCTAssertFalse(summary.contains(fixtureURL.path))
        XCTAssertFalse(summary.contains(fixtureURL.lastPathComponent))
        XCTAssertFalse(summary.contains("\"rows\""))
    }

    @MainActor
    func testFailedStoreDiagnosticsStayAggregate() {
        let store = DashboardStore.failed(loadError: "Missing snapshot at /private/secret/path/dashboard.json", sourcePath: "/private/secret/path/dashboard.json")
        let summary = SettingsDiagnostics.summary(store: store, appVersion: "1.0", build: "1")
        XCTAssertTrue(summary.contains("Snapshot Loaded: no"))
        XCTAssertTrue(summary.contains("Aggregate Rows: 0"))
        XCTAssertTrue(summary.contains("Date Span: unavailable"))
        XCTAssertFalse(summary.contains("secret"))
        XCTAssertFalse(summary.contains("dashboard.json"))
    }

    // MARK: - Snapshot file inspection

    func testSiblingFilesPresenceOnly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let snapshot = dir.appendingPathComponent("dashboard.json")
        try FileManager.default.copyItem(at: fixtureURL, to: snapshot)
        try "{}".write(to: dir.appendingPathComponent("days.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("eras.json"), atomically: true, encoding: .utf8)

        XCTAssertEqual(SettingsDataInspector.dataDirectoryURL(for: snapshot.path)?.path, dir.standardizedFileURL.path)
        XCTAssertTrue(SettingsDataInspector.snapshotExists(for: snapshot.path))

        let statuses = SettingsDataInspector.siblingStatuses(for: snapshot.path)
        XCTAssertEqual(statuses.map(\.fileName), SettingsDataInspector.siblingFileNames)
        XCTAssertEqual(statuses.filter(\.isAvailable).map(\.fileName), ["days.json", "eras.json"])
        XCTAssertEqual(statuses.filter { !$0.isAvailable }.map(\.fileName), ["replay.json", "insights.json", "statistics.json", "songs.json", "discovery.json"])

        XCTAssertTrue(SettingsDataInspector.siblingStatuses(for: nil).allSatisfy { !$0.isAvailable })
        XCTAssertFalse(SettingsDataInspector.snapshotExists(for: nil))
    }

    // MARK: - Settings window

    @MainActor
    func testSettingsWindowInstantiationAndLayout() {
        _ = NSApplication.shared
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }
        let store = DashboardStore.load(path: fixtureURL.path)
        let controller = SettingsWindowController(store: store, settings: settings)
        guard let window = controller.window else {
            XCTFail("Settings window missing")
            return
        }

        XCTAssertEqual(window.title, "Settings")
        XCTAssertEqual(window.contentMinSize, NSSize(width: 560, height: 420))
        XCTAssertEqual(window.toolbar?.items.count, SettingsSection.allCases.count)
        XCTAssertEqual(window.toolbar?.items.map(\.label), SettingsSection.allCases.map(\.title))

        let sizes: [(CGFloat, CGFloat)] = [(600, 460), (720, 520)]
        for section in SettingsSection.allCases {
            controller.selectSection(section)
            XCTAssertEqual(controller.selectedSection, section)
            for (width, height) in sizes {
                window.setContentSize(NSSize(width: width, height: height))
                window.contentView?.layoutSubtreeIfNeeded()
                window.contentView?.displayIfNeeded()

                guard let content = window.contentView else {
                    XCTFail("Missing content view")
                    continue
                }
                XCTAssertEqual(content.bounds.width, width, accuracy: 0.5)
                XCTAssertEqual(content.bounds.height, height, accuracy: 0.5)
                XCTAssertFalse(content.hasAmbiguousLayout, "Ambiguous layout at \(width)x\(height) in \(section)")
                XCTAssertNil(firstAmbiguousSubview(in: content), "Ambiguous subview in \(section) at \(width)x\(height)")
                XCTAssertGreaterThan(content.subviews.first?.frame.width ?? content.frame.width, 0)
            }
        }
    }

    @MainActor
    func testToolbarSwitchesSections() throws {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }
        let store = DashboardStore.load(path: fixtureURL.path)
        let controller = SettingsWindowController(store: store, settings: settings)
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let delegate = try XCTUnwrap(toolbar.delegate)
        let allowed = delegate.toolbarAllowedItemIdentifiers?(toolbar) ?? []
        XCTAssertEqual(allowed.count, SettingsSection.allCases.count)

        let dataIdentifier = allowed[2]
        let item = try XCTUnwrap(
            delegate.toolbar?(toolbar, itemForItemIdentifier: dataIdentifier, willBeInsertedIntoToolbar: true)
        )
        XCTAssertEqual(item.label, SettingsSection.data.title)
        XCTAssertTrue((item.target as AnyObject?) === controller)
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(controller.responds(to: action))
        XCTAssertEqual(delegate.toolbarSelectableItemIdentifiers?(toolbar), allowed)
    }

    @MainActor
    func testCopyActionsWritePasteboard() {
        _ = NSApplication.shared
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }
        let store = DashboardStore.load(path: fixtureURL.path)
        let controller = SettingsWindowController(store: store, settings: settings)

        XCTAssertEqual(controller.copySnapshotPath(), fixtureURL.path)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), fixtureURL.path)

        let copied = controller.copyDiagnostics()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), copied)
        XCTAssertTrue(copied.contains("Aggregate Rows: 19"))
        XCTAssertFalse(copied.contains("Artist"))
        XCTAssertFalse(copied.contains("Genre"))
        XCTAssertFalse(copied.contains(fixtureURL.path))
    }

    // MARK: - CLI flag

    func testShowSettingsFlagParsing() {
        let plain = LaunchOptions(args: ["ListeningHistory", "/tmp/snapshot.json"])
        XCTAssertFalse(plain.showSettings)
        XCTAssertEqual(plain.snapshotPath, "/tmp/snapshot.json")

        let flagged = LaunchOptions(args: ["ListeningHistory", "--show-settings", "--snapshot", "/tmp/other.json"])
        XCTAssertTrue(flagged.showSettings)
        XCTAssertEqual(flagged.snapshotPath, "/tmp/other.json")

        let positional = LaunchOptions(args: ["ListeningHistory", "--show-settings", "/tmp/third.json"])
        XCTAssertTrue(positional.showSettings)
        XCTAssertEqual(positional.snapshotPath, "/tmp/third.json")
    }

    // MARK: - Dark-only shell

    func testSettingsSectionsExcludeAppearance() {
        XCTAssertEqual(SettingsSection.allCases, [.general, .motion, .data, .diagnostics, .privacy])
        XCTAssertEqual(SettingsSection.allCases.map(\.title), ["General", "Motion", "Data", "Diagnostics", "Privacy"])
        XCTAssertFalse(SettingsSection.allCases.map(\.rawValue).contains("appearance"))
        XCTAssertFalse(SettingsSection.allCases.map(\.title).contains("Appearance"))
    }

    @MainActor
    func testSettingsWindowIsAlwaysDark() throws {
        _ = NSApplication.shared
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }
        let store = DashboardStore.load(path: fixtureURL.path)
        let controller = SettingsWindowController(store: store, settings: settings)
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertTrue(window.effectiveAppearance.isDarkAppearance)
        let toolbar = try XCTUnwrap(window.toolbar)
        XCTAssertEqual(toolbar.items.count, 5)
        XCTAssertFalse(toolbar.items.map(\.label).contains("Appearance"))
        for section in SettingsSection.allCases {
            controller.selectSection(section)
            XCTAssertEqual(controller.selectedSection, section)
            let content = try XCTUnwrap(window.contentView)
            XCTAssertGreaterThan(content.frame.width, 0)
        }
    }

    @MainActor
    private func firstAmbiguousSubview(in view: NSView) -> NSView? {
        for subview in view.subviews {
            if subview.hasAmbiguousLayout { return subview }
            if let nested = firstAmbiguousSubview(in: subview) { return nested }
        }
        return nil
    }
}
