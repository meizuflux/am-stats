import AppKit
import XCTest
@testable import ListeningHistory

final class DarkModeTests: XCTestCase {
    private let aqua = NSAppearance(named: .aqua)!
    private let darkAqua = NSAppearance(named: .darkAqua)!

    private func resolved(_ color: NSColor, appearance: NSAppearance) -> NSColor {
        var output = color
        appearance.performAsCurrentDrawingAppearance {
            output = color.usingColorSpace(.sRGB) ?? color
        }
        return output
    }

    private func luminance(_ color: NSColor, appearance: NSAppearance) -> CGFloat {
        let r = resolved(color, appearance: appearance)
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r.redComponent) + 0.7152 * linear(r.greenComponent) + 0.0722 * linear(r.blueComponent)
    }

    private func contrast(_ a: NSColor, _ b: NSColor, appearance: NSAppearance) -> CGFloat {
        let l1 = luminance(a, appearance: appearance)
        let l2 = luminance(b, appearance: appearance)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func rgb(_ color: NSColor, appearance: NSAppearance) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let c = resolved(color, appearance: appearance)
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    private func assertNear(_ a: CGFloat, _ b: CGFloat, accuracy: CGFloat = 0.012, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a, b, accuracy: accuracy, message, file: file, line: line)
    }

    // MARK: - Contrast

    func testThemeAndInsightTextTokensMeetWCAGContrastInDark() {
        let darkBackgrounds = [
            Theme.canvas, Theme.sidebar, Theme.surface, Theme.surfaceSubtle,
            Theme.surfaceHover, Theme.raspberryTint,
            InsightPalette.ivory, InsightPalette.surface, InsightPalette.surfaceMuted,
            InsightPalette.surfaceHover, InsightPalette.violetSoft
        ]
        let darkForegrounds = [
            Theme.textPrimary, Theme.textSecondary, Theme.textTertiary,
            Theme.raspberryDeep
        ]
        for fg in darkForegrounds {
            for bg in darkBackgrounds {
                XCTAssertGreaterThanOrEqual(
                    contrast(fg, bg, appearance: darkAqua), 4.5,
                    "Dark text token is below 4.5:1"
                )
            }
        }
        for fg in [InsightPalette.graphite, InsightPalette.secondary, InsightPalette.tertiary, InsightPalette.violetDeep] {
            for bg in [InsightPalette.ivory, InsightPalette.surface, InsightPalette.surfaceMuted,
                       InsightPalette.surfaceHover, InsightPalette.violetSoft] {
                XCTAssertGreaterThanOrEqual(
                    contrast(fg, bg, appearance: darkAqua), 4.5,
                    "Dark insight text token is below 4.5:1"
                )
            }
        }
        // Key controls: white glyphs on deep accent fills.
        XCTAssertGreaterThanOrEqual(contrast(NSColor.white, Theme.raspberryDeepFill, appearance: darkAqua), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(NSColor.white, ReplayPalette.irisFill, appearance: darkAqua), 4.5)
        // Replay ink tokens stay legible on dark paper.
        for fg in [InsightPalette.inkText, InsightPalette.inkSecondary, InsightPalette.inkTertiary] {
            for bg in [InsightPalette.ink, InsightPalette.inkSurface] {
                XCTAssertGreaterThanOrEqual(contrast(fg, bg, appearance: darkAqua), 4.5)
            }
        }
        // Onboarding error/status copy on its dark fills.
        XCTAssertGreaterThanOrEqual(contrast(OnboardingPalette.errorText, OnboardingPalette.errorBackground, appearance: darkAqua), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(OnboardingPalette.errorDetailText, OnboardingPalette.errorBackground, appearance: darkAqua), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(OnboardingPalette.failureText, OnboardingPalette.errorBackground, appearance: darkAqua), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(OnboardingPalette.successText, Theme.canvas, appearance: darkAqua), 4.5)
    }

    func testThemeTokensAreFixedDarkWithNoLightVariants() {
        for color in [Theme.canvas, Theme.sidebar, Theme.surface, Theme.surfaceSubtle,
                      Theme.surfaceHover, Theme.border, Theme.textPrimary, Theme.textSecondary,
                      Theme.raspberry, Theme.raspberryDeep, InsightPalette.ivory,
                      InsightPalette.surface, ReplayPalette.paper, ReplayPalette.ink] {
            let underAqua = rgb(color, appearance: aqua)
            let underDark = rgb(color, appearance: darkAqua)
            assertNear(underAqua.r, underDark.r)
            assertNear(underAqua.g, underDark.g)
            assertNear(underAqua.b, underDark.b)
        }

        let canvas = rgb(Theme.canvas, appearance: darkAqua)
        assertNear(canvas.r, 0x14 / 255.0)
        assertNear(canvas.g, 0x14 / 255.0)
        assertNear(canvas.b, 0x16 / 255.0)
        let primary = rgb(Theme.textPrimary, appearance: darkAqua)
        XCTAssertGreaterThan(primary.r, 0.9)
        let surface = rgb(InsightPalette.surface, appearance: darkAqua)
        assertNear(surface.r, 0x24 / 255.0)

        // Genre palette is fixed dark; other/unknown grays stay visible on dark surfaces.
        let genreAqua = rgb(Theme.genreColor(for: "Genre 01"), appearance: aqua)
        let genreDark = rgb(Theme.genreColor(for: "Genre 01"), appearance: darkAqua)
        assertNear(genreAqua.r, genreDark.r)
        let unknown = rgb(Theme.genreColor(forKey: "genre:unknown", name: "Unknown genre"), appearance: darkAqua)
        XCTAssertGreaterThan(unknown.r, 0.4)
        let other = rgb(Theme.genreColor(forKey: "genre:other", name: "Other"), appearance: darkAqua)
        XCTAssertGreaterThan(other.r, 0.2)
        XCTAssertEqual(Theme.genreHex(forKey: "genre:unknown", name: "Unknown genre"), Theme.unknownGenreHex)
        XCTAssertEqual(Theme.genreHex(forKey: "genre:other", name: "Other"), Theme.otherGenreHex)

        let canvasSIMD = Theme.simdColor(Theme.canvas, appearance: darkAqua)
        assertNear(CGFloat(canvasSIMD.x), 0x14 / 255.0, accuracy: 0.005)
        let genreSIMD = Theme.genreSIMD(forKey: "genre:unknown", name: "Unknown genre", appearance: darkAqua)
        XCTAssertGreaterThan(genreSIMD.x, 0.4)
    }

    // MARK: - Preferences

    @MainActor
    func testAppSettingsHasNoAppearanceSetting() {
        let suite = "DarkModeTests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(
            AppSettings.Key.all,
            [
                AppSettings.Key.defaultRange,
                AppSettings.Key.reduceMotionPolicy,
                AppSettings.Key.startWithSidebarCollapsed,
                AppSettings.Key.fetchMissingArtworkFromApple
            ]
        )
        XCTAssertFalse(AppSettings.Key.all.contains("amstats.settings.appearance"))
        XCTAssertFalse(AppSettings.Key.all.contains { $0.lowercased().contains("appearance") })

        let settings = AppSettings(defaults: defaults)
        // A legacy stored appearance preference is ignored and cleared by reset.
        defaults.set("light", forKey: "amstats.settings.appearance")
        settings.defaultRange = .days90
        settings.reduceMotionPolicy = .alwaysReduce
        settings.startWithSidebarCollapsed = true
        settings.fetchMissingArtworkFromApple = false
        XCTAssertEqual(AppSettings(defaults: defaults).defaultRange, .days90)
        XCTAssertEqual(AppSettings(defaults: defaults).reduceMotionPolicy, .alwaysReduce)
        XCTAssertTrue(AppSettings(defaults: defaults).startWithSidebarCollapsed)
        XCTAssertFalse(AppSettings(defaults: defaults).fetchMissingArtworkFromApple)

        settings.resetToDefaults()
        XCTAssertEqual(settings.defaultRange, AppSettings.fallbackDefaultRange)
        XCTAssertEqual(settings.reduceMotionPolicy, AppSettings.fallbackReduceMotionPolicy)
        XCTAssertFalse(settings.startWithSidebarCollapsed)
        XCTAssertTrue(settings.fetchMissingArtworkFromApple)
        XCTAssertNil(defaults.object(forKey: "amstats.settings.appearance"))
    }

    @MainActor
    func testLaunchOptionsRejectsRemovedAppearanceFlag() {
        let usage = LaunchOptions.usage
        XCTAssertFalse(usage.lowercased().contains("--appearance"))
        XCTAssertFalse(usage.lowercased().contains("system, light, or dark"))

        XCTAssertNotNil(LaunchOptions(args: ["app", "--appearance", "dark"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--appearance=light"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--appearance=system"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--appearance"]).parseError)
        XCTAssertNotNil(LaunchOptions(args: ["app", "--show-settings", "--appearance", "dark", "/tmp/snapshot.json"]).parseError)

        let valid = LaunchOptions(args: ["app", "--show-settings", "/tmp/snapshot.json"])
        XCTAssertNil(valid.parseError)
        XCTAssertTrue(valid.showSettings)
        XCTAssertEqual(valid.snapshotPath, "/tmp/snapshot.json")
    }

    // MARK: - App-wide dark enforcement

    @MainActor
    func testDarkAppearanceForcesApplicationWindowsAndReportsDark() {
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer { app.appearance = original }
        DarkAppearance.apply(to: app)
        XCTAssertEqual(app.appearance?.name, .darkAqua)
        XCTAssertEqual(DarkAppearance.aqua?.name, .darkAqua)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        DarkAppearance.apply(to: window)
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertTrue(window.effectiveAppearance.isDarkAppearance)
        window.orderOut(nil)
    }

    @MainActor
    func testDashboardAndSettingsWindowsForceDarkAppearance() throws {
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer { app.appearance = original }
        DarkAppearance.apply(to: app)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dark-only-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)

        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertTrue(window.effectiveAppearance.isDarkAppearance)
        XCTAssertEqual(window.backgroundColor.usingColorSpace(.sRGB)?.redComponent ?? 0, Theme.canvas.usingColorSpace(.sRGB)?.redComponent ?? 1, accuracy: 0.01)

        let settings = SettingsWindowController(store: store, settings: AppSettings(defaults: UserDefaults(suiteName: "dark-only-settings-\(UUID().uuidString)")!))
        let settingsWindow = try XCTUnwrap(settings.window)
        defer { settingsWindow.close() }
        XCTAssertEqual(settingsWindow.appearance?.name, .darkAqua)
        XCTAssertTrue(settingsWindow.effectiveAppearance.isDarkAppearance)
    }

    @MainActor
    func testResolvedColorsAndLayersStayDarkUnderAqua() throws {
        let card = CardView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        XCTAssertEqual(card.layer?.backgroundColor, darkAqua.resolvedCGColor(Theme.surface))
        XCTAssertEqual(card.layer?.shadowColor, darkAqua.resolvedCGColor(Theme.cardShadowColor))
        XCTAssertEqual(card.layer?.shadowOpacity ?? 0, Theme.cardShadowOpacity, accuracy: 0.001)
        XCTAssertGreaterThan(card.layer?.shadowOpacity ?? 0, 0.2)
        XCTAssertEqual(card.layer?.borderColor, darkAqua.resolvedCGColor(Theme.borderSubtle))

        let layerView = LayerSurfaceView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        layerView.backgroundColorProvider = { Theme.controlSurface }
        layerView.layoutSubtreeIfNeeded()
        XCTAssertEqual(layerView.layer?.backgroundColor, darkAqua.resolvedCGColor(Theme.controlSurface))

        let chip = FilterChipButton()
        chip.setArtist("Synthetic Artist")
        XCTAssertEqual(chip.layer?.backgroundColor, darkAqua.resolvedCGColor(Theme.raspberryTint))

        let accent = AccentButton(title: "Show all")
        accent.activeStyle = true
        XCTAssertEqual(accent.layer?.backgroundColor, darkAqua.resolvedCGColor(Theme.raspberryTint))
    }

    @MainActor
    func testSnapshotCaptureRendersDarkPixels() throws {
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer { app.appearance = original }
        DarkAppearance.apply(to: app)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dark-capture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        window.setContentSize(NSSize(width: 1140, height: 854))
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()

        let out = dir.appendingPathComponent("overview.png")
        try SnapshotCapture.renderView(content, controller: controller, scale: 1.0, to: out)
        let data = try Data(contentsOf: out)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        // Sample the detail canvas near the hero: must be the fixed dark canvas, not light.
        let pixel = try XCTUnwrap(rep.colorAt(x: min(rep.pixelsWide - 1, 420), y: min(rep.pixelsHigh - 1, 120)))
        let rgb = try XCTUnwrap(pixel.usingColorSpace(.sRGB))
        XCTAssertLessThan(rgb.brightnessComponent, 0.3)
        XCTAssertGreaterThan(rgb.brightnessComponent, 0.01)
        XCTAssertGreaterThanOrEqual(rgb.blueComponent, rgb.redComponent)
    }

    @MainActor
    func testDashboardLayersAndChartsRenderDarkUnderAqua() throws {
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer { app.appearance = original }
        DarkAppearance.apply(to: app)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dark-charts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        // Even if a caller forces Aqua, the dashboard remains dark.
        window.appearance = aqua
        content.layoutSubtreeIfNeeded()
        window.appearance = NSAppearance(named: .darkAqua)
        content.layoutSubtreeIfNeeded()

        let root = try XCTUnwrap(content as? LayerSurfaceView)
        XCTAssertEqual(root.layer?.backgroundColor, darkAqua.resolvedCGColor(Theme.canvas))
        XCTAssertEqual(controller.navigation.layer?.backgroundColor, darkAqua.resolvedCGColor(Theme.sidebar))
        XCTAssertEqual(controller.dayDetailView.layer?.backgroundColor, darkAqua.resolvedCGColor(Theme.surface))

        let darkCanvas = rgb(Theme.canvas, appearance: darkAqua)
        let barClear = controller.barChartView.mtkView.clearColor
        let donutClear = controller.donutChartView.mtkView.clearColor
        assertNear(CGFloat(barClear.red), darkCanvas.r, accuracy: 0.01)
        assertNear(CGFloat(barClear.green), darkCanvas.g, accuracy: 0.01)
        assertNear(CGFloat(barClear.blue), darkCanvas.b, accuracy: 0.01)
        assertNear(CGFloat(donutClear.red), darkCanvas.r, accuracy: 0.01)
        assertNear(CGFloat(donutClear.blue), darkCanvas.b, accuracy: 0.01)

        let insight = InsightSurfaceView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        insight.fillColor = InsightPalette.surface
        insight.appearance = aqua
        insight.layoutSubtreeIfNeeded()
        XCTAssertEqual(insight.layer?.backgroundColor, darkAqua.resolvedCGColor(InsightPalette.surface))
    }
}
