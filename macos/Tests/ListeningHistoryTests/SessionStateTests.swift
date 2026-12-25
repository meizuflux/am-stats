import AppKit
import XCTest
@testable import ListeningHistory

final class SessionStateTests: XCTestCase {
    private func makeStore(_ label: String = UUID().uuidString) -> (SessionStateStore, UserDefaults, String) {
        let suite = "ListeningHistory.SessionStateTests.\(label).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (SessionStateStore(defaults: defaults), defaults, suite)
    }

    private func makeFixtureDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-state-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        return dir
    }

    @MainActor
    private func makeSettings() -> (AppSettings, UserDefaults, String) {
        let suite = "ListeningHistory.SessionStateTests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (AppSettings(defaults: defaults), defaults, suite)
    }

    // MARK: - Store round-trip

    func testPersistenceRoundTripInIsolatedSuite() {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = SessionState(
            windowFrame: SessionState.Frame(x: 140, y: 120, width: 1040, height: 720),
            section: HistorySection.songs.rawValue,
            sidebarCollapsed: true,
            overviewRange: TimeRange.days90.rawValue,
            overviewPeriod: SessionState.Period(kind: "year", lowerDay: 100, upperDay: 200)
        )
        store.save(state)

        let reloaded = SessionStateStore(defaults: defaults).load()
        XCTAssertEqual(reloaded, state)
        XCTAssertEqual(reloaded?.resolvedSection, .songs)
        XCTAssertEqual(reloaded?.resolvedRange, .days90)

        store.clear()
        XCTAssertNil(store.load())
    }

    func testCorruptStoredDataFallsBackToNil() {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(Data("not-json".utf8), forKey: SessionStateStore.storageKey)
        XCTAssertNil(store.load())

        defaults.set("plain string", forKey: SessionStateStore.storageKey)
        XCTAssertNil(store.load())

        defaults.set(Data("{}".utf8), forKey: SessionStateStore.storageKey)
        let empty = store.load()
        XCTAssertNotNil(empty)
        XCTAssertNil(empty?.windowFrame)
        XCTAssertNil(empty?.resolvedSection)
        XCTAssertNil(empty?.resolvedRange)
    }

    func testUnknownSectionRangePeriodAndInvalidFrameFallback() throws {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let bad = SessionState(
            windowFrame: SessionState.Frame(x: .nan, y: 10, width: 1000, height: 700),
            section: 99,
            sidebarCollapsed: true,
            overviewRange: 45,
            overviewPeriod: SessionState.Period(kind: "decade", lowerDay: 20, upperDay: 10)
        )
        store.save(bad)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertNil(loaded.windowFrame)
        XCTAssertNil(loaded.section)
        XCTAssertNil(loaded.overviewRange)
        XCTAssertNil(loaded.overviewPeriod)
        // Unrelated valid values survive sanitization.
        XCTAssertEqual(loaded.sidebarCollapsed, true)
    }

    // MARK: - Frame clamping

    func testFrameClampDefaultsWhenMissingOrTooSmall() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let expected = NSRect(x: 150, y: 23, width: 1140, height: 854)

        XCTAssertEqual(SessionFrameClamp.resolve(saved: nil, visibleFrames: [screen]), expected)
        XCTAssertEqual(
            SessionFrameClamp.resolve(
                saved: SessionState.Frame(x: 200, y: 200, width: 800, height: 700),
                visibleFrames: [screen]
            ),
            expected
        )
        XCTAssertEqual(
            SessionFrameClamp.resolve(
                saved: SessionState.Frame(x: 200, y: 200, width: 1000, height: 600),
                visibleFrames: [screen]
            ),
            expected
        )
    }

    func testFrameClampRejectsOffscreenAndCorrupt() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let expected = NSRect(x: 150, y: 23, width: 1140, height: 854)

        XCTAssertEqual(
            SessionFrameClamp.resolve(
                saved: SessionState.Frame(x: -5000, y: -5000, width: 1000, height: 700),
                visibleFrames: [screen]
            ),
            expected
        )
        XCTAssertEqual(
            SessionFrameClamp.resolve(
                saved: SessionState.Frame(x: .infinity, y: 100, width: 1000, height: 700),
                visibleFrames: [screen]
            ),
            expected
        )
        XCTAssertEqual(
            SessionFrameClamp.resolve(
                saved: SessionState.Frame(x: 100, y: 100, width: -1000, height: 700),
                visibleFrames: [screen]
            ),
            expected
        )
    }

    func testFrameClampShrinksHugeAndKeepsPartiallyOffscreenVisible() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)

        let huge = SessionFrameClamp.resolve(
            saved: SessionState.Frame(x: -200, y: -300, width: 3000, height: 2500),
            visibleFrames: [screen]
        )
        XCTAssertEqual(huge, NSRect(x: 0, y: 0, width: 1440, height: 900))

        let partial = SessionFrameClamp.resolve(
            saved: SessionState.Frame(x: 1200, y: 100, width: 900, height: 660),
            visibleFrames: [screen]
        )
        XCTAssertEqual(partial, NSRect(x: 540, y: 100, width: 900, height: 660))
    }

    func testFrameClampAcceptsMinimumSizeAndMultiScreen() {
        let primary = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = NSRect(x: 1440, y: 0, width: 1280, height: 800)

        let minSize = SessionFrameClamp.resolve(
            saved: SessionState.Frame(x: 100, y: 100, width: 900, height: 660),
            visibleFrames: [primary]
        )
        XCTAssertEqual(minSize, NSRect(x: 100, y: 100, width: 900, height: 660))

        let onSecondary = SessionFrameClamp.resolve(
            saved: SessionState.Frame(x: 1600, y: 80, width: 1000, height: 700),
            visibleFrames: [primary, secondary]
        )
        XCTAssertEqual(onSecondary, NSRect(x: 1600, y: 80, width: 1000, height: 700))
    }

    // MARK: - Controller integration

    @MainActor
    func testControllerRestoresSectionRangeSidebarAndFrame() throws {
        _ = NSApplication.shared
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (sessionStore, defaults, suite) = makeStore("integration")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (settings, settingsDefaults, settingsSuite) = makeSettings()
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }
        let snapshotPath = dir.appendingPathComponent("dashboard.json").path

        let first = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: sessionStore,
            settings: settings
        )
        defer { first.window?.close() }
        first.setRange(.days90)
        first.navigation.select(.songs)
        first.navigation.toggleSidebar(animated: false)
        let requestedFrame = NSRect(x: 120, y: 120, width: 1000, height: 700)
        first.window?.setFrame(requestedFrame, display: false)
        first.saveSessionState()

        let persisted = try XCTUnwrap(sessionStore.load())
        XCTAssertEqual(persisted.section, HistorySection.songs.rawValue)
        XCTAssertEqual(persisted.overviewRange, TimeRange.days90.rawValue)
        XCTAssertEqual(persisted.sidebarCollapsed, true)
        XCTAssertEqual(persisted.windowFrame, SessionState.Frame(rect: requestedFrame))

        // Persisted payload is structural only; no fixture artist names leak in.
        let rawData = try XCTUnwrap(defaults.data(forKey: SessionStateStore.storageKey))
        let rawText = String(decoding: rawData, as: UTF8.self)
        XCTAssertFalse(rawText.contains("Artist"))
        XCTAssertFalse(rawText.contains("Genre"))

        let second = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: sessionStore,
            settings: settings
        )
        defer { second.window?.close() }

        XCTAssertEqual(second.currentSection, .songs)
        XCTAssertEqual(second.store.selectedRange, .days90)
        XCTAssertTrue(second.navigation.isSidebarCollapsed)
        let expectedFrame = SessionFrameClamp.resolve(
            saved: persisted.windowFrame,
            visibleFrames: NSScreen.screens.map(\.visibleFrame)
        )
        let restoredFrame = try XCTUnwrap(second.window?.frame)
        XCTAssertEqual(restoredFrame.origin.x, expectedFrame.origin.x, accuracy: 1)
        XCTAssertEqual(restoredFrame.origin.y, expectedFrame.origin.y, accuracy: 1)
        XCTAssertEqual(restoredFrame.size.width, expectedFrame.size.width, accuracy: 1)
        XCTAssertEqual(restoredFrame.size.height, expectedFrame.size.height, accuracy: 1)
    }

    @MainActor
    func testSidebarSessionStateTakesPrecedenceOverFreshSetting() throws {
        _ = NSApplication.shared
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotPath = dir.appendingPathComponent("dashboard.json").path
        let (settings, settingsDefaults, settingsSuite) = makeSettings()
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }
        settings.startWithSidebarCollapsed = true

        // Fresh user falls back to the Settings preference.
        let (freshStore, freshDefaults, freshSuite) = makeStore("fresh")
        defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
        let fresh = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: freshStore,
            settings: settings
        )
        defer { fresh.window?.close() }
        XCTAssertTrue(fresh.navigation.isSidebarCollapsed)

        // A saved session state wins, including an explicitly expanded sidebar.
        let (savedStore, savedDefaults, savedSuite) = makeStore("saved")
        defer { savedDefaults.removePersistentDomain(forName: savedSuite) }
        savedStore.save(SessionState(
            section: HistorySection.overview.rawValue,
            sidebarCollapsed: false,
            overviewRange: TimeRange.days30.rawValue
        ))
        let restored = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: savedStore,
            settings: settings
        )
        defer { restored.window?.close() }
        XCTAssertFalse(restored.navigation.isSidebarCollapsed)
        XCTAssertEqual(restored.currentSection, .overview)
    }

    @MainActor
    func testControllerRestoresYearsPeriodDescriptor() throws {
        _ = NSApplication.shared
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotPath = dir.appendingPathComponent("dashboard.json").path
        let (sessionStore, defaults, suite) = makeStore("period")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (settings, settingsDefaults, settingsSuite) = makeSettings()
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }

        let first = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: sessionStore,
            settings: settings
        )
        defer { first.window?.close() }
        first.navigation.select(.years)
        let year2023 = try XCTUnwrap(ListeningPeriod.years(in: first.store).first { $0.title == "2023" })
        first.navigation.onPeriod?(year2023)
        XCTAssertEqual(first.store.period?.title, "2023")
        first.saveSessionState()

        let persisted = try XCTUnwrap(sessionStore.load())
        XCTAssertEqual(persisted.section, HistorySection.years.rawValue)
        XCTAssertEqual(persisted.overviewPeriod?.kind, "year")
        XCTAssertEqual(persisted.overviewPeriod?.lowerDay, year2023.days.lowerBound)
        XCTAssertEqual(persisted.overviewPeriod?.upperDay, year2023.days.upperBound)

        let second = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: sessionStore,
            settings: settings
        )
        defer { second.window?.close() }
        XCTAssertEqual(second.currentSection, .years)
        XCTAssertEqual(second.store.period?.title, "2023")
        XCTAssertEqual(second.store.period?.days, year2023.days)
    }

    @MainActor
    func testRestoringWIPSectionFallsBackAndNoDashboardStateDoesNotOverwrite() throws {
        _ = NSApplication.shared
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotPath = dir.appendingPathComponent("dashboard.json").path
        let (sessionStore, defaults, suite) = makeStore("missing")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (settings, settingsDefaults, settingsSuite) = makeSettings()
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }

        sessionStore.save(SessionState(
            section: HistorySection.replay.rawValue,
            sidebarCollapsed: true,
            overviewRange: TimeRange.days7.rawValue
        ))
        let restored = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: sessionStore,
            settings: settings
        )
        defer { restored.window?.close() }
        XCTAssertEqual(restored.currentSection, .overview)
        XCTAssertEqual(restored.store.selectedRange, .days7)
        XCTAssertTrue(restored.navigation.isSidebarCollapsed)

        // A dashboard that failed to load must not crash or overwrite state.
        let badStore = DashboardStore.load(path: dir.appendingPathComponent("missing.json").path)
        XCTAssertNotNil(badStore.loadError)
        let broken = DashboardWindowController(
            store: badStore,
            sessionStore: sessionStore,
            settings: settings
        )
        defer { broken.window?.close() }
        broken.saveSessionState()
        let persisted = try XCTUnwrap(sessionStore.load())
        XCTAssertEqual(persisted.sidebarCollapsed, true)
        XCTAssertEqual(persisted.overviewRange, TimeRange.days7.rawValue)
    }

    @MainActor
    func testResetKeepsFrameAndSidebarState() throws {
        _ = NSApplication.shared
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshotPath = dir.appendingPathComponent("dashboard.json").path
        let (sessionStore, defaults, suite) = makeStore("reset")
        defer { defaults.removePersistentDomain(forName: suite) }
        let (settings, settingsDefaults, settingsSuite) = makeSettings()
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }

        let controller = DashboardWindowController(
            store: DashboardStore.load(path: snapshotPath),
            sessionStore: sessionStore,
            settings: settings
        )
        defer { controller.window?.close() }
        let requestedFrame = NSRect(x: 130, y: 130, width: 1000, height: 700)
        controller.window?.setFrame(requestedFrame, display: false)
        controller.navigation.toggleSidebar(animated: false)
        controller.setRange(.days90)
        controller.resetView()

        // Home resets to its saved home year (latest year when available), or All Time.
        if let homeYear = controller.homeYear {
            XCTAssertEqual(controller.store.period, homeYear)
        } else {
            XCTAssertNil(controller.store.period)
        }
        XCTAssertEqual(controller.store.selectedRange, .allTime)
        let saved = try XCTUnwrap(sessionStore.load())
        XCTAssertEqual(saved.windowFrame, SessionState.Frame(rect: requestedFrame))
        XCTAssertEqual(saved.sidebarCollapsed, true)
        XCTAssertEqual(saved.overviewRange, TimeRange.allTime.rawValue)
        XCTAssertEqual(saved.section, HistorySection.overview.rawValue)
    }
}
