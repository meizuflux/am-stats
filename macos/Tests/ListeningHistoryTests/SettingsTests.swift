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

    private func syntheticPNGData() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 8,
            pixelsHigh: 8,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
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
        XCTAssertTrue(settings.fetchMissingArtworkFromApple)
        XCTAssertTrue(AppSettings.fallbackFetchMissingArtworkFromApple)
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
        defaults.set("yes", forKey: AppSettings.Key.fetchMissingArtworkFromApple)

        XCTAssertEqual(settings.defaultRange, .days30)
        XCTAssertEqual(settings.reduceMotionPolicy, .followSystem)
        XCTAssertFalse(settings.startWithSidebarCollapsed)
        XCTAssertTrue(settings.fetchMissingArtworkFromApple)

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
        try Data().write(to: dir.appendingPathComponent("listening.duckdb"))
        try "{}".write(to: dir.appendingPathComponent("days.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("eras.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("topography.json"), atomically: true, encoding: .utf8)

        XCTAssertEqual(SettingsDataInspector.dataDirectoryURL(for: snapshot.path)?.path, dir.standardizedFileURL.path)
        XCTAssertTrue(SettingsDataInspector.snapshotExists(for: snapshot.path))

        let statuses = SettingsDataInspector.siblingStatuses(for: snapshot.path)
        XCTAssertEqual(SettingsDataInspector.siblingFileNames, [
            "listening.duckdb",
            "days.json",
            "replay.json",
            "insights.json",
            "statistics.json",
            "songs.json",
            "song_behavior.json",
            "eras.json",
            "library_insights.json",
            "discovery.json",
            "topography.json"
        ])
        XCTAssertEqual(statuses.map(\.fileName), SettingsDataInspector.siblingFileNames)
        XCTAssertEqual(statuses.filter(\.isAvailable).map(\.fileName), [
            "listening.duckdb",
            "days.json",
            "eras.json",
            "topography.json"
        ])
        XCTAssertEqual(statuses.filter { !$0.isAvailable }.map(\.fileName), [
            "replay.json",
            "insights.json",
            "statistics.json",
            "songs.json",
            "song_behavior.json",
            "library_insights.json",
            "discovery.json"
        ])

        XCTAssertTrue(SettingsDataInspector.siblingStatuses(for: nil).allSatisfy { !$0.isAvailable })
        XCTAssertFalse(SettingsDataInspector.snapshotExists(for: nil))
    }

    @MainActor
    func testSnapshotFooterCopyMentionsDuckDBAndSiblings() {
        let footer = SettingsWindowController.snapshotFooterText
        XCTAssertTrue(footer.contains("DuckDB"))
        XCTAssertTrue(footer.contains("verified aggregate sibling files"))
        XCTAssertFalse(footer.contains("Only the aggregate dashboard.json"))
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
        XCTAssertNil(window.toolbar, "Settings uses the custom dark tab bar instead of stock toolbar chrome")
        XCTAssertEqual(controller.tabBar.buttons.count, SettingsSection.allCases.count)
        XCTAssertEqual(controller.tabBar.buttons.map(\.section), SettingsSection.allCases)
        XCTAssertEqual(controller.tabBar.buttons.map { $0.accessibilityLabel() }, SettingsSection.allCases.map { "\($0.title) settings section" })

        let sizes: [(CGFloat, CGFloat)] = [(560, 420), (600, 460), (720, 520), (900, 700)]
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
                XCTAssertEqual(controller.tabBar.frame.height, SettingsTabBarView.preferredHeight, accuracy: 0.5)
                XCTAssertEqual(controller.tabBar.frame.width, width, accuracy: 0.5)
                XCTAssertEqual(controller.tabBar.frame.minY, content.bounds.height - controller.tabBar.frame.height, accuracy: 0.5)
                // Every pill must fit inside the bar without overlap at min width.
                let frames = controller.tabBar.buttons.map { $0.convert($0.bounds, to: controller.tabBar) }
                for (index, frame) in frames.enumerated() {
                    XCTAssertGreaterThanOrEqual(frame.minX, -0.5)
                    XCTAssertLessThanOrEqual(frame.maxX, controller.tabBar.bounds.width + 0.5)
                    XCTAssertEqual(frame.midY, controller.tabBar.bounds.midY, accuracy: 40)
                    if index > 0 {
                        XCTAssertGreaterThanOrEqual(frame.minX, frames[index - 1].maxX + 2.5, "Tab pills collide at \(width)x\(height)")
                    }
                }
                // Content host sits below the tab bar and fills the remainder.
                if let contentHost = controller.tabBar.superview?.subviews.first(where: { $0 !== controller.tabBar }) {
                    let hostFrame = contentHost.convert(contentHost.bounds, to: content)
                    XCTAssertEqual(hostFrame.minY, 0, accuracy: 0.5)
                    XCTAssertEqual(hostFrame.maxY, content.bounds.height - SettingsTabBarView.preferredHeight, accuracy: 0.5)
                    XCTAssertEqual(hostFrame.width, width, accuracy: 0.5)
                }
            }
        }
    }

    @MainActor
    private func keyEvent(_ keyCode: UInt16, characters: String, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    @MainActor
    func testSettingsTabBarFullLabelHitAreaSelectionSyncAndAX() throws {
        _ = NSApplication.shared
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }
        let store = DashboardStore.load(path: fixtureURL.path)
        let controller = SettingsWindowController(store: store, settings: settings)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 560, height: 420))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()

        let bar = controller.tabBar
        XCTAssertTrue(bar.isAccessibilityElement())
        XCTAssertEqual(bar.accessibilityRole(), .tabGroup)
        XCTAssertEqual(bar.accessibilityLabel(), "Settings sections")
        XCTAssertEqual(bar.buttons.count, 3)
        XCTAssertEqual(controller.selectedSection, .general)
        XCTAssertEqual(bar.selectedSection, .general)

        for (index, button) in bar.buttons.enumerated() {
            XCTAssertTrue(button.isAccessibilityElement())
            XCTAssertEqual(button.accessibilityRole(), .radioButton)
            XCTAssertEqual((button.accessibilityValue() as? NSNumber)?.intValue, index == 0 ? 1 : 0)
            XCTAssertEqual(button.state, index == 0 ? .on : .off)
            // The pill's entire frame, including the far label end, is the hit target.
            let labelPoint = NSPoint(x: button.labelRectInBounds.maxX - 2, y: button.labelRectInBounds.midY)
            let shell = try XCTUnwrap(bar.superview)
            XCTAssertTrue(bar.hitTest(button.convert(labelPoint, to: shell)) === button,
                          "Label region of \(button.section) must be clickable")
            let iconPoint = NSPoint(x: 10, y: button.bounds.midY)
            XCTAssertTrue(bar.hitTest(button.convert(iconPoint, to: shell)) === button,
                          "Icon region of \(button.section) must be clickable")
            XCTAssertGreaterThan(button.frame.width, button.labelRectInBounds.width + 30)
            XCTAssertTrue(button.subviews.isEmpty, "No subview may sit above the pill hit target")
        }

        // Mouse clicks on a pill synchronize controller, selected state and AX values.
        bar.buttons[1].performClick(nil)
        XCTAssertEqual(controller.selectedSection, .data)
        XCTAssertEqual(bar.selectedSection, .data)
        for (index, button) in bar.buttons.enumerated() {
            XCTAssertEqual(button.state, index == 1 ? .on : .off)
            XCTAssertEqual((button.accessibilityValue() as? NSNumber)?.intValue, index == 1 ? 1 : 0)
        }

        // Programmatic selection keeps the bar and radio values in sync.
        controller.selectSection(.diagnostics)
        XCTAssertEqual(bar.selectedSection, .diagnostics)
        XCTAssertEqual(bar.buttons[2].state, .on)
        XCTAssertEqual((bar.buttons[2].accessibilityValue() as? NSNumber)?.intValue, 1)
        XCTAssertEqual(bar.buttons[1].state, .off)
        XCTAssertEqual((bar.buttons[1].accessibilityValue() as? NSNumber)?.intValue, 0)
        XCTAssertEqual((bar.accessibilitySelectedChildren() as? [NSView])?.first === bar.buttons[2], true)

        // Keyboard: focus, left/right move selection and focus, wrapping at ends.
        let general = bar.buttons[0]
        XCTAssertTrue(window.makeFirstResponder(general))
        XCTAssertTrue(general.acceptsFirstResponder)
        XCTAssertTrue(general.showsFocusRing)
        general.keyDown(with: keyEvent(124, characters: "\u{F703}", window: window))
        XCTAssertEqual(controller.selectedSection, .data)
        XCTAssertTrue(window.firstResponder === bar.buttons[1])
        XCTAssertTrue(bar.buttons[1].showsFocusRing)
        XCTAssertFalse(general.showsFocusRing)
        bar.buttons[1].keyDown(with: keyEvent(123, characters: "\u{F702}", window: window))
        XCTAssertEqual(controller.selectedSection, .general)
        bar.buttons[0].keyDown(with: keyEvent(123, characters: "\u{F702}", window: window))
        XCTAssertEqual(controller.selectedSection, .diagnostics, "Left from the first tab wraps to the last")
        XCTAssertTrue(window.firstResponder === bar.buttons[2])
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

    func testSettingsSectionsConsolidatedToGeneralDataDiagnostics() {
        XCTAssertEqual(SettingsSection.allCases, [.general, .data, .diagnostics])
        XCTAssertEqual(SettingsSection.allCases.map(\.title), ["General", "Data", "Diagnostics"])
        for removed in ["appearance", "motion", "privacy"] {
            XCTAssertFalse(SettingsSection.allCases.map(\.rawValue).contains(removed))
        }
        XCTAssertFalse(ArtworkPrivacyCopy.disclosure.lowercased().contains("turn off anytime in settings"))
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
        XCTAssertNil(window.toolbar)
        XCTAssertEqual(controller.tabBar.buttons.count, 3)
        XCTAssertFalse(controller.tabBar.buttons.map(\.section.title).contains("Appearance"))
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

    // MARK: - Artwork cache settings & inspector

    @MainActor
    func testArtworkCacheLimitDefaultsPersistenceAndInvalidFallback() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        XCTAssertEqual(settings.artworkCacheMaxBytes, 500 * 1024 * 1024)
        XCTAssertEqual(settings.artworkCacheLimit, .megabytes500)
        XCTAssertEqual(ArtworkCacheLimit.allCases.map(\.title), ["250 MB", "500 MB", "1 GB", "Unlimited"])
        XCTAssertEqual(ArtworkCacheLimit.megabytes250.byteCount, 250 * 1024 * 1024)
        XCTAssertEqual(ArtworkCacheLimit.gigabytes1.byteCount, 1024 * 1024 * 1024)
        XCTAssertNil(ArtworkCacheLimit.unlimited.byteCount)
        XCTAssertEqual(ArtworkCacheLimit.unlimited.maxBytesForDefaults, 0)
        XCTAssertEqual(ArtworkCacheLimit.currentMaxBytes(defaults: defaults), 500 * 1024 * 1024)

        settings.artworkCacheLimit = .gigabytes1
        XCTAssertEqual(settings.artworkCacheMaxBytes, 1024 * 1024 * 1024)
        let reloadedGB = AppSettings(defaults: defaults)
        XCTAssertEqual(reloadedGB.artworkCacheLimit, .gigabytes1)
        XCTAssertEqual(reloadedGB.artworkCacheMaxBytes, 1024 * 1024 * 1024)
        XCTAssertEqual(ArtworkCacheLimit.currentMaxBytes(defaults: defaults), 1024 * 1024 * 1024)

        settings.artworkCacheLimit = .unlimited
        let reloadedUnlimited = AppSettings(defaults: defaults)
        XCTAssertEqual(reloadedUnlimited.artworkCacheLimit, .unlimited)
        XCTAssertEqual(reloadedUnlimited.artworkCacheMaxBytes, 0)
        XCTAssertNil(ArtworkCacheLimit.currentMaxBytes(defaults: defaults))

        settings.artworkCacheLimit = .megabytes250
        XCTAssertEqual(AppSettings(defaults: defaults).artworkCacheMaxBytes, 250 * 1024 * 1024)

        // Unknown persisted values fall back to the 500 MB default rather than 0/unlimited.
        defaults.set(12_345, forKey: AppSettings.Key.artworkCacheMaxBytes)
        XCTAssertEqual(settings.artworkCacheLimit, .megabytes500)
        XCTAssertEqual(settings.artworkCacheMaxBytes, 500 * 1024 * 1024)
        XCTAssertEqual(ArtworkCacheLimit.currentMaxBytes(defaults: defaults), 500 * 1024 * 1024)
    }

    @MainActor
    func testArtworkCacheInspectorModelRefreshFilterClearAndPrefetchMessage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-artwork-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AppArtworkCache(directoryURL: root)
        try cache.ensureDirectories()
        let png = syntheticPNGData()
        let remoteFile = cache.remoteDirectoryURL.appendingPathComponent("remote.img")
        try png.write(to: remoteFile)
        let playlistFile = cache.playlistsDirectoryURL.appendingPathComponent("playlist.png")
        try png.write(to: playlistFile)

        let model = ArtworkCacheInspectorModel(inspector: ArtworkCacheInspector(cache: cache))
        XCTAssertEqual(model.filter, .all)
        XCTAssertFalse(model.isInspectorPresented)
        XCTAssertEqual(model.cacheDirectoryURL, root.standardizedFileURL)

        await model.refresh()
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        let stats = try XCTUnwrap(model.stats)
        XCTAssertEqual(stats.remoteCount, 1)
        XCTAssertEqual(stats.playlistsCount, 1)
        XCTAssertEqual(stats.localCount, 0)
        XCTAssertEqual(stats.totalBytes, Int64(png.count * 2))
        XCTAssertEqual(model.entries.count, 2)
        XCTAssertEqual(model.filteredEntries.count, 2)

        model.filter = .remote
        XCTAssertEqual(model.filteredEntries.map(\.bucket), [.remote])
        model.filter = .playlists
        XCTAssertEqual(model.filteredEntries.map(\.bucket), [.playlists])
        model.filter = .local
        XCTAssertTrue(model.filteredEntries.isEmpty)
        model.filter = .all
        XCTAssertEqual(ArtworkCacheFilter.allCases.map(\.title), ["All", "Music.app", "Apple CDN", "Playlists"])

        await model.clearRemoteCache()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.stats?.remoteCount, 0)
        XCTAssertEqual(model.stats?.playlistsCount, 1)
        XCTAssertEqual(model.entries.map(\.bucket), [.playlists])
        XCTAssertFalse(FileManager.default.fileExists(atPath: remoteFile.path))

        await model.clearAllCache()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.stats?.totalCount, 0)
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: playlistFile.path))

        // Under XCTest live artwork fetching is disabled, so Settings explains why nothing was prefetched.
        let summary = await model.prefetchTopCovers(beside: nil)
        XCTAssertTrue(summary.warmedCatalogIDs.isEmpty)
        XCTAssertEqual(model.prefetchMessage?.contains("Artwork lookup is off"), true)
    }

    @MainActor
    func testSettingsWindowArtworkCacheSectionInspectorStateAndPrefetchTrigger() async throws {
        _ = NSApplication.shared
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-window-artwork-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AppArtworkCache(directoryURL: root)
        try cache.ensureDirectories()
        try syntheticPNGData().write(to: cache.remoteDirectoryURL.appendingPathComponent("cached.img"))

        let store = DashboardStore.load(path: fixtureURL.path)
        let controller = SettingsWindowController(
            store: store,
            settings: settings,
            artworkCache: ArtworkCacheInspector(cache: cache)
        )
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.appearance?.name, .darkAqua)

        controller.selectSection(.data)
        try await waitUntil { controller.artworkCacheModel.stats?.remoteCount == 1 }
        XCTAssertEqual(controller.artworkCacheModel.stats?.remoteCount, 1)
        XCTAssertEqual(controller.artworkCacheModel.stats?.totalCount, 1)

        controller.showArtworkCacheInspector()
        XCTAssertTrue(controller.artworkCacheModel.isInspectorPresented)
        try await waitUntil { controller.artworkCacheModel.entries.count == 1 }
        XCTAssertEqual(controller.artworkCacheModel.entries.first?.bucket, .remote)
        XCTAssertEqual(controller.artworkCacheModel.entries.first?.byteSize, Int64(syntheticPNGData().count))

        // Triggering Prefetch from Settings surfaces feedback without live network access under XCTest.
        controller.requestTopCoversPrefetch()
        try await waitUntil { controller.artworkCacheModel.prefetchMessage != nil }
        XCTAssertEqual(controller.artworkCacheModel.prefetchMessage?.contains("Artwork lookup is off"), true)

        // Persisted max cache size updates through the same settings object used by the Data tab.
        settings.artworkCacheLimit = .megabytes250
        XCTAssertEqual(AppSettings(defaults: defaults).artworkCacheLimit, .megabytes250)
        XCTAssertEqual(controller.settings.artworkCacheLimit, .megabytes250)
    }

}
