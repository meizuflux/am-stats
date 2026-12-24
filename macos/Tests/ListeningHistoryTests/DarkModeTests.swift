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
        let rgb = resolved(color, appearance: appearance)
        let r = resolved(rgb, appearance: aqua)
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
        let c = resolved(resolved(color, appearance: appearance), appearance: aqua)
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    private func assertNear(_ a: CGFloat, _ b: CGFloat, accuracy: CGFloat = 0.012, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a, b, accuracy: accuracy, message, file: file, line: line)
    }

    // MARK: - Contrast

    func testThemeAndInsightTextTokensMeetWCAGContrastInLightAndDark() {
        let lightBackgrounds = [
            Theme.canvas, Theme.sidebar, Theme.surface, Theme.surfaceSubtle,
            Theme.surfaceHover, Theme.raspberryTint
        ]
        let lightForegrounds = [
            Theme.textPrimary, Theme.textSecondary, Theme.textTertiary,
            Theme.raspberryDeep, Theme.raspberry
        ]
        for fg in lightForegrounds {
            for bg in lightBackgrounds {
                XCTAssertGreaterThanOrEqual(
                    contrast(fg, bg, appearance: aqua), 4.5,
                    "Light text token is below 4.5:1"
                )
            }
        }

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
        for fg in [InsightPalette.graphite, InsightPalette.secondary, InsightPalette.tertiary, InsightPalette.violetDeep] {
            for bg in [InsightPalette.ivory, InsightPalette.surface, InsightPalette.surfaceMuted,
                       InsightPalette.surfaceHover, InsightPalette.violetSoft] {
                XCTAssertGreaterThanOrEqual(
                    contrast(fg, bg, appearance: aqua), 4.5,
                    "Light insight text token is below 4.5:1"
                )
            }
        }
        // White glyphs on accent fills.
        XCTAssertGreaterThanOrEqual(contrast(NSColor.white, Theme.raspberry, appearance: aqua), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(NSColor.white, Theme.raspberry, appearance: darkAqua), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(NSColor.white, InsightPalette.violet, appearance: darkAqua), 4.5)
        // Replay ink tokens stay legible in both appearances.
        for fg in [InsightPalette.inkText, InsightPalette.inkSecondary, InsightPalette.inkTertiary] {
            for bg in [InsightPalette.ink, InsightPalette.inkSurface] {
                XCTAssertGreaterThanOrEqual(contrast(fg, bg, appearance: darkAqua), 4.5)
                XCTAssertGreaterThanOrEqual(contrast(fg, bg, appearance: aqua), 4.5)
            }
        }
    }

    func testDynamicColorsResolvePerAppearance() {
        let canvasLight = rgb(Theme.canvas, appearance: aqua)
        let canvasDark = rgb(Theme.canvas, appearance: darkAqua)
        assertNear(canvasLight.r, 0xFC / 255.0)
        assertNear(canvasLight.b, 0xFA / 255.0)
        assertNear(canvasDark.r, 0x14 / 255.0)
        assertNear(canvasDark.g, 0x14 / 255.0)
        assertNear(canvasDark.b, 0x18 / 255.0)

        let primaryLight = rgb(Theme.textPrimary, appearance: aqua)
        let primaryDark = rgb(Theme.textPrimary, appearance: darkAqua)
        XCTAssertLessThan(primaryLight.r, 0.2)
        XCTAssertGreaterThan(primaryDark.r, 0.9)
        XCTAssertNotEqual(primaryLight.r, primaryDark.r)

        let surfaceLight = rgb(InsightPalette.surface, appearance: aqua)
        let surfaceDark = rgb(InsightPalette.surface, appearance: darkAqua)
        assertNear(surfaceLight.r, 1.0)
        assertNear(surfaceDark.r, 0x1C / 255.0)

        // Genre palette adapts (unknown/other grays stay visible on dark surfaces).
        let genreLight = rgb(Theme.genreColor(for: "Genre 01"), appearance: aqua)
        let genreDark = rgb(Theme.genreColor(for: "Genre 01"), appearance: darkAqua)
        XCTAssertNotEqual(genreLight.r, genreDark.r)
        let unknownDark = rgb(Theme.genreColor(forKey: "genre:unknown", name: "Unknown genre"), appearance: darkAqua)
        XCTAssertGreaterThan(unknownDark.r, 0.4)
        let otherDark = rgb(Theme.genreColor(forKey: "genre:other", name: "Other"), appearance: darkAqua)
        XCTAssertGreaterThan(otherDark.r, 0.2)
        XCTAssertNotEqual(rgb(Theme.genreColor(forKey: "genre:other", name: "Other"), appearance: aqua).r, otherDark.r)

        // SIMD resolution honors the supplied appearance.
        let darkCanvasSIMD = Theme.simdColor(Theme.canvas, appearance: darkAqua)
        let lightCanvasSIMD = Theme.simdColor(Theme.canvas, appearance: aqua)
        XCTAssertNotEqual(darkCanvasSIMD.x, lightCanvasSIMD.x)
        assertNear(CGFloat(darkCanvasSIMD.x), 0x14 / 255.0, accuracy: 0.005)
        let genreSIMD = Theme.genreSIMD(forKey: "genre:unknown", name: "Unknown genre", appearance: darkAqua)
        XCTAssertGreaterThan(genreSIMD.x, 0.4)
    }

    // MARK: - Preferences

    @MainActor
    func testAppSettingsAppearancePersistenceDefaultAndInvalidFallback() {
        let suite = "DarkModeTests.appearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.appearance, .system)

        settings.appearance = .dark
        XCTAssertEqual(settings.appearance, .dark)
        XCTAssertEqual(defaults.string(forKey: AppSettings.Key.appearance), "dark")
        XCTAssertEqual(AppSettings(defaults: defaults).appearance, .dark)

        defaults.set("sepia", forKey: AppSettings.Key.appearance)
        XCTAssertEqual(AppSettings(defaults: defaults).appearance, .system)

        defaults.set("light", forKey: AppSettings.Key.appearance)
        XCTAssertEqual(AppSettings(defaults: defaults).appearance, .light)

        settings.resetToDefaults()
        XCTAssertEqual(settings.appearance, .system)
        XCTAssertNil(defaults.object(forKey: AppSettings.Key.appearance))
    }

    @MainActor
    func testAppearanceModesAndLaunchOptionParsing() {
        XCTAssertNil(AppearanceMode.system.nsAppearance)
        XCTAssertEqual(AppearanceMode.light.nsAppearance?.name, .aqua)
        XCTAssertEqual(AppearanceMode.dark.nsAppearance?.name, .darkAqua)
        XCTAssertEqual(AppearanceMode.allCases.map(\.title), ["System", "Light", "Dark"])

        XCTAssertEqual(LaunchOptions(args: ["app", "--appearance", "dark"]).appearance, .dark)
        XCTAssertEqual(LaunchOptions(args: ["app", "--appearance=light"]).appearance, .light)
        XCTAssertEqual(LaunchOptions(args: ["app", "--appearance=system"]).appearance, .system)
        XCTAssertNil(LaunchOptions(args: ["app", "--appearance=neon"]).appearance)
        XCTAssertNil(LaunchOptions(args: ["app", "--appearance"]).appearance)
        XCTAssertNil(LaunchOptions(args: ["app", "--appearance", "--verify"]).appearance)
        XCTAssertEqual(LaunchOptions(args: ["app", "--show-settings", "--appearance", "dark", "/tmp/snapshot.json"]).appearance, .dark)
        XCTAssertTrue(LaunchOptions(args: ["app", "--show-settings", "--appearance", "dark", "/tmp/snapshot.json"]).showSettings)
    }

    // MARK: - Live switching and layer/chart refresh

    @MainActor
    func testApplyingAppearanceUpdatesApplicationAndResolvedCtrlColors() {
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer { app.appearance = original }

        AppearanceSupport.apply(.dark, to: app)
        XCTAssertEqual(app.appearance?.name, .darkAqua)

        AppearanceSupport.apply(.light, to: app)
        XCTAssertEqual(app.appearance?.name, .aqua)

        AppearanceSupport.apply(.system, to: app)
        XCTAssertNil(app.appearance)
    }

    @MainActor
    func testLiveAppearanceSwitchRefreshesLayersAndChartsWithoutStaleColors() throws {
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer {
            app.appearance = original
            AppearanceSupport.apply(.system, to: app)
        }

        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        XCTAssertNil(store.loadError)
        AppearanceSupport.apply(.light, to: app)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        controller.refreshAppearance()
        content.layoutSubtreeIfNeeded()

        let lightCanvas = rgb(Theme.canvas, appearance: aqua)
        let darkCanvas = rgb(Theme.canvas, appearance: darkAqua)
        let lightSurface = rgb(Theme.surface, appearance: aqua)
        let darkSurface = rgb(Theme.surface, appearance: darkAqua)
        let lightSidebar = rgb(Theme.sidebar, appearance: aqua)
        let darkSidebar = rgb(Theme.sidebar, appearance: darkAqua)

        func assertLayer(_ view: NSView?, matches color: NSColor, appearance: NSAppearance, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
            guard let cg = view?.layer?.backgroundColor else {
                XCTFail("Missing layer background: \(label)", file: file, line: line)
                return
            }
            let converted = NSColor(cgColor: cg) ?? .clear
            let expected = rgb(color, appearance: appearance)
            let actual = rgb(converted, appearance: appearance)
            XCTAssertEqual(actual.r, expected.r, accuracy: 0.012, "\(label) red", file: file, line: line)
            XCTAssertEqual(actual.g, expected.g, accuracy: 0.012, "\(label) green", file: file, line: line)
            XCTAssertEqual(actual.b, expected.b, accuracy: 0.012, "\(label) blue", file: file, line: line)
        }

        // Light state.
        assertLayer(content, matches: Theme.canvas, appearance: aqua, "content light")
        assertLayer(controller.navigation, matches: Theme.sidebar, appearance: aqua, "sidebar light")
        assertLayer(controller.dayDetailView, matches: Theme.surface, appearance: aqua, "day detail light")
        let lightBarClear = controller.barChartView.mtkView.clearColor
        assertNear(CGFloat(lightBarClear.red), lightCanvas.r, accuracy: 0.01)
        assertNear(CGFloat(lightBarClear.blue), lightCanvas.b, accuracy: 0.01)
        XCTAssertEqual(controller.barChartView.mtkView.clearColor.red, controller.donutChartView.mtkView.clearColor.red, accuracy: 0.001)

        // Switch to dark live.
        AppearanceSupport.apply(.dark, to: app)
        controller.refreshAppearance()
        content.layoutSubtreeIfNeeded()

        assertLayer(content, matches: Theme.canvas, appearance: darkAqua, "content dark")
        assertLayer(controller.navigation, matches: Theme.sidebar, appearance: darkAqua, "sidebar dark")
        assertLayer(controller.dayDetailView, matches: Theme.surface, appearance: darkAqua, "day detail dark")
        let darkBarClear = controller.barChartView.mtkView.clearColor
        let darkDonutClear = controller.donutChartView.mtkView.clearColor
        assertNear(CGFloat(darkBarClear.red), darkCanvas.r, accuracy: 0.01)
        assertNear(CGFloat(darkBarClear.green), darkCanvas.g, accuracy: 0.01)
        assertNear(CGFloat(darkBarClear.blue), darkCanvas.b, accuracy: 0.01)
        assertNear(CGFloat(darkDonutClear.red), darkCanvas.r, accuracy: 0.01)
        assertNear(CGFloat(darkDonutClear.blue), darkCanvas.b, accuracy: 0.01)
        XCTAssertGreaterThan(abs(lightBarClear.red - darkBarClear.red), 0.5)

        // Card and InsightSurface layers refresh on appearance changes.
        let card = CardView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        let cardWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        cardWindow.contentView = card
        cardWindow.appearance = aqua
        AppearanceSupport.refresh(windows: [cardWindow])
        assertLayer(card, matches: Theme.surface, appearance: aqua, "card light")
        var cg = NSColor(cgColor: card.layer?.backgroundColor ?? NSColor.clear.cgColor) ?? .clear
        var comps = rgb(cg, appearance: aqua)
        XCTAssertEqual(comps.r, lightSurface.r, accuracy: 0.012)

        cardWindow.appearance = darkAqua
        AppearanceSupport.refresh(windows: [cardWindow])
        cg = NSColor(cgColor: card.layer?.backgroundColor ?? NSColor.clear.cgColor) ?? .clear
        comps = rgb(cg, appearance: darkAqua)
        XCTAssertEqual(comps.r, darkSurface.r, accuracy: 0.012)
        assertLayer(controller.navigation, matches: Theme.sidebar, appearance: darkAqua, "sidebar still dark")

        let insightSurface = InsightSurfaceView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        insightSurface.fillColor = InsightPalette.surface
        let insightWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        insightWindow.contentView = insightSurface
        insightWindow.appearance = darkAqua
        AppearanceSupport.refresh(windows: [insightWindow])
        assertLayer(insightSurface, matches: InsightPalette.surface, appearance: darkAqua, "insight surface dark")

        // Accent fills and text tokens have distinct light/dark values.
        XCTAssertNotEqual(lightSidebar.r, darkSidebar.r)
        XCTAssertNotEqual(lightSurface.r, darkSurface.r)
    }
}
