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


    func testSettingsSectionsConsolidatedToGeneralDataDiagnostics() {
        XCTAssertEqual(SettingsSection.allCases, [.general, .data, .diagnostics])
        XCTAssertEqual(SettingsSection.allCases.map(\.title), ["General", "Data", "Diagnostics"])
        for removed in ["appearance", "motion", "privacy"] {
            XCTAssertFalse(SettingsSection.allCases.map(\.rawValue).contains(removed))
        }
        XCTAssertFalse(ArtworkPrivacyCopy.disclosure.lowercased().contains("turn off anytime in settings"))
    }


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
    func testShowWorkInProgressSectionsDefaultsPersistenceAndReset() {
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        XCTAssertFalse(settings.showWorkInProgressSections)
        XCTAssertFalse(AppSettings.fallbackShowWorkInProgressSections)

        settings.showWorkInProgressSections = true
        XCTAssertTrue(settings.showWorkInProgressSections)
        XCTAssertTrue(AppSettings(defaults: defaults).showWorkInProgressSections)

        settings.resetToDefaults()
        XCTAssertFalse(settings.showWorkInProgressSections)

        defaults.set("maybe", forKey: AppSettings.Key.showWorkInProgressSections)
        XCTAssertFalse(settings.showWorkInProgressSections)
    }

    @MainActor
    func testSidebarHidesWorkInProgressSectionsAndEmptyExploreGroupByDefault() {
        _ = NSApplication.shared
        let store = DashboardStore.load(path: fixtureURL.path)
        XCTAssertNil(store.loadError)
        let (settings, defaults, suite) = makeSettings()
        defer { cleanup(defaults, suite: suite) }

        let nav = HistoryNavigation(store: store, settings: settings)
        XCTAssertEqual(nav.visibleSectionTitles, ["Overview", "Calendar", "Songs", "Artists", "Albums", "Playlists"])
        XCTAssertEqual(nav.visibleGroupTitles, ["History", "Library"])
        XCTAssertFalse(nav.isSectionVisible(.eras))
        XCTAssertFalse(nav.isSectionVisible(.discovery))
        XCTAssertFalse(nav.isSectionVisible(.insights))
        XCTAssertFalse(nav.isSectionVisible(.replay))

        settings.showWorkInProgressSections = true
        XCTAssertEqual(
            nav.visibleSectionTitles,
            ["Overview", "Calendar", "Timeline", "Songs", "Artists", "Albums", "Playlists", "Discovery", "Insights", "Replay"]
        )
        XCTAssertEqual(nav.visibleGroupTitles, ["History", "Library", "Explore"])
        XCTAssertTrue(nav.isSectionVisible(.eras))
        XCTAssertTrue(nav.isSectionVisible(.discovery))
        XCTAssertTrue(nav.isSectionVisible(.insights))
        XCTAssertTrue(nav.isSectionVisible(.replay))

        // Selecting a section must not accidentally reveal hidden WIP placeholders.
        nav.select(.songs)
        settings.showWorkInProgressSections = false
        XCTAssertEqual(nav.visibleSectionTitles, ["Overview", "Calendar", "Songs", "Artists", "Albums", "Playlists"])
        XCTAssertEqual(nav.visibleGroupTitles, ["History", "Library"])

        // Raw values and sidebar order remain compatible for saved sessions and menus.
        XCTAssertEqual(HistorySection.eras.rawValue, 2)
        XCTAssertEqual(HistorySection.statistics.rawValue, 5)
        XCTAssertEqual(
            HistorySection.sidebarOrder,
            [.overview, .years, .eras, .songs, .artists, .albums, .library, .discovery, .insights, .replay]
        )
    }

    @MainActor
    func testTopBarSearchClearButtonAndEscapeClearEditorText() {
        _ = NSApplication.shared
        let backButton = NSButton()
        let forwardButton = NSButton()
        let collapseButton = NSButton()
        for button in [backButton, forwardButton, collapseButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        let topBar = UnifiedTopBarView(
            backButton: backButton,
            forwardButton: forwardButton,
            collapseButton: collapseButton
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        topBar.attach(to: window)

        var submitted: [String] = []
        topBar.onSearchSubmit = { submitted.append($0) }

        XCTAssertTrue(topBar.searchClearButton.isHidden)
        XCTAssertEqual(topBar.searchClearButton.accessibilityLabel(), "Clear search")

        topBar.searchField.stringValue = "synthetic query"
        topBar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: topBar.searchField))
        XCTAssertFalse(topBar.searchClearButton.isHidden)

        topBar.searchClearButton.performClick(nil)
        XCTAssertEqual(topBar.searchField.stringValue, "")
        XCTAssertTrue(topBar.searchClearButton.isHidden)
        XCTAssertTrue(submitted.isEmpty)

        let editor = NSTextView()
        editor.string = "synthetic query"
        topBar.searchField.stringValue = "synthetic query"
        topBar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: topBar.searchField))
        XCTAssertTrue(
            topBar.control(
                topBar.searchField,
                textView: editor,
                doCommandBy: #selector(NSResponder.cancelOperation(_:))
            )
        )
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(topBar.searchField.stringValue, "")
        XCTAssertTrue(topBar.searchClearButton.isHidden)

        // Escape on an already empty field still resigns first responder as before.
        XCTAssertTrue(
            topBar.control(
                topBar.searchField,
                textView: editor,
                doCommandBy: #selector(NSResponder.cancelOperation(_:))
            )
        )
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

}
