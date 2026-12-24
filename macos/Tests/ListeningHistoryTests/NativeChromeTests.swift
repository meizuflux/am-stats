import AppKit
import XCTest
@testable import ListeningHistory

final class NativeChromeTests: XCTestCase {
    @MainActor
    private func makeFixtureDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("native-chrome-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: InsightTestSupport.dashboardFixtureURL,
            to: dir.appendingPathComponent("dashboard.json")
        )
        return dir
    }

    @MainActor
    private func makeController() throws -> (DashboardWindowController, NSWindow, NSView, URL) {
        _ = NSApplication.shared
        let dir = try makeFixtureDirectory()
        let store = DashboardStore.load(path: dir.appendingPathComponent("dashboard.json").path)
        XCTAssertNil(store.loadError)
        let controller = DashboardWindowController(store: store)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        return (controller, window, content, dir)
    }

    @MainActor
    private func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for sub in view.subviews {
            result.append(contentsOf: descendants(of: sub, as: type))
        }
        return result
    }

    // MARK: - Policy

    func testGlassPolicySelectionMatrix() {
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(
                osSupportsGlass: true, reduceTransparency: false,
                increaseContrast: false, forceFallback: false
            ),
            .glass
        )
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(
                osSupportsGlass: false, reduceTransparency: false,
                increaseContrast: false, forceFallback: false
            ),
            .translucentFallback
        )
        // Reduce Transparency and Increase Contrast always select the solid tonal path.
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(
                osSupportsGlass: true, reduceTransparency: true,
                increaseContrast: false, forceFallback: false
            ),
            .solidFallback
        )
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(
                osSupportsGlass: true, reduceTransparency: false,
                increaseContrast: true, forceFallback: false
            ),
            .solidFallback
        )
        XCTAssertEqual(
            LiquidGlassPolicy.surfaceKind(
                osSupportsGlass: true, reduceTransparency: false,
                increaseContrast: false, forceFallback: true
            ),
            .solidFallback
        )
    }

    func testGlassPolicyEnvironmentOverrideParsing() {
        XCTAssertFalse(LiquidGlassPolicy.environmentForcesFallback([:]))
        XCTAssertFalse(LiquidGlassPolicy.environmentForcesFallback(["AM_STATS_DISABLE_GLASS": "0"]))
        XCTAssertFalse(LiquidGlassPolicy.environmentForcesFallback(["AM_STATS_DISABLE_GLASS": "false"]))
        XCTAssertFalse(LiquidGlassPolicy.environmentForcesFallback(["AM_STATS_DISABLE_GLASS": " no "]))
        XCTAssertTrue(LiquidGlassPolicy.environmentForcesFallback(["AM_STATS_DISABLE_GLASS": "1"]))
        XCTAssertTrue(LiquidGlassPolicy.environmentForcesFallback(["AM_STATS_DISABLE_GLASS": "yes"]))
    }

    // MARK: - Surface installation

    @MainActor
    func testGlassSurfaceSelectsExpectedImplementationPerKind() {
        let surface = LiquidGlassSurfaceView(configuration: .init(
            style: .regular,
            cornerRadius: 10,
            tintColor: Theme.controlGlassTint,
            interactive: true,
            fallbackMaterial: .headerView,
            fallbackColor: Theme.controlSurface,
            fallbackBorderColor: Theme.border,
            fallbackBorderWidth: 0.75,
            groupingSpacing: 8
        ))

        surface.applySurface(kind: .solidFallback)
        XCTAssertEqual(surface.effectiveSurfaceKind, .solidFallback)
        XCTAssertNil(surface.installedGlassView)
        XCTAssertNil(surface.installedEffectView)
        XCTAssertEqual(surface.layer?.backgroundColor, Theme.controlSurface.cgColor)
        XCTAssertEqual(surface.layer?.borderWidth ?? 0, 0.75, accuracy: 0.001)

        surface.applySurface(kind: .translucentFallback)
        XCTAssertEqual(surface.effectiveSurfaceKind, .translucentFallback)
        XCTAssertNil(surface.installedGlassView)
        XCTAssertEqual(surface.installedEffectView?.material, .headerView)
        XCTAssertEqual(surface.installedEffectView?.state, .active)

        surface.applySurface(kind: .glass)
        if #available(macOS 26.0, *) {
            XCTAssertEqual(surface.effectiveSurfaceKind, .glass)
            let host = surface.installedGlassView
            XCTAssertNotNil(host)
            // Grouped surfaces are hosted inside an NSGlassEffectContainerView.
            XCTAssertTrue(host is NSGlassEffectContainerView)
            let glassViews = descendants(of: surface, as: NSGlassEffectView.self)
            XCTAssertEqual(glassViews.count, 1)
            let glass = glassViews.first
            XCTAssertEqual(glass?.cornerRadius, 10)
            XCTAssertEqual(
                glass?.tintColor,
                surface.effectiveAppearance.resolvedColor(Theme.controlGlassTint)
            )
            if #available(macOS 27.0, *) {
                XCTAssertEqual(glass?.effectIsInteractive, true)
            }
        } else {
            XCTAssertEqual(surface.effectiveSurfaceKind, .translucentFallback)
        }
    }

    @MainActor
    func testSidebarBackdropAndUtilityGroupUsePolicySurface() throws {
        let (controller, window, content, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        window.setContentSize(NSSize(width: 1140, height: 854))
        content.layoutSubtreeIfNeeded()

        let surfaces = descendants(of: content, as: LiquidGlassSurfaceView.self)
        XCTAssertEqual(surfaces.count, 2)

        let nav = try XCTUnwrap(controller.navigation)
        let navSurfaces = descendants(of: nav, as: LiquidGlassSurfaceView.self)
        XCTAssertEqual(navSurfaces.count, 1)
        let backdrop = try XCTUnwrap(navSurfaces.first)
        XCTAssertEqual(backdrop.frame, nav.bounds)
        XCTAssertFalse(backdrop.configuration.interactive)

        // The utility range/reset cluster is hosted in a glass group with interactive glass.
        let rangeGroup = try XCTUnwrap(surfaces.first { $0 !== backdrop })
        XCTAssertTrue(rangeGroup.configuration.interactive)
        XCTAssertNotNil(rangeGroup.configuration.groupingSpacing)
        XCTAssertFalse(descendants(of: rangeGroup, as: NSSegmentedControl.self).isEmpty)
        if !LiquidGlassPolicy.environmentForcesFallback() {
            let expected = LiquidGlassPolicy.currentSurfaceKind()
            XCTAssertEqual(backdrop.effectiveSurfaceKind, expected)
            XCTAssertEqual(rangeGroup.effectiveSurfaceKind, expected)
        } else {
            XCTAssertEqual(backdrop.effectiveSurfaceKind, .solidFallback)
            XCTAssertEqual(rangeGroup.effectiveSurfaceKind, .solidFallback)
        }
    }

    // MARK: - Window chrome

    @MainActor
    func testWindowChromeConfigurationAndMinimumSize() throws {
        let (controller, window, content, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }

        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titleVisibility == .hidden)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)
        XCTAssertFalse(window.isMovableByWindowBackground)
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertEqual(window.minSize, NSSize(width: 900, height: 660))
        XCTAssertEqual(window.title, "Listening History")
        // No forced light appearance: the shell follows system/Settings appearance.
        XCTAssertNil(window.appearance)

        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(content.bounds.width, 900, accuracy: 1)
        XCTAssertEqual(content.bounds.height, 660, accuracy: 1)

        let nav = try XCTUnwrap(controller.navigation)
        XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
        XCTAssertEqual(nav.frame.height, content.bounds.height, accuracy: 1)
    }

    @MainActor
    func testSidebarHeaderClearsTrafficLightRegion() throws {
        let (controller, window, content, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        window.setContentSize(NSSize(width: 1140, height: 854))
        content.layoutSubtreeIfNeeded()

        let nav = try XCTUnwrap(controller.navigation)
        let navInContent = nav.convert(nav.bounds, to: content)
        let contentTop = content.isFlipped ? content.bounds.minY : content.bounds.maxY

        func distanceFromTop(_ rect: NSRect) -> CGFloat {
            content.isFlipped ? rect.minY - contentTop : contentTop - rect.maxY
        }

        let collapseRect = controller.navigation.collapseButton.convert(
            controller.navigation.collapseButton.bounds, to: content
        )
        XCTAssertGreaterThanOrEqual(
            distanceFromTop(collapseRect), NativeChrome.sidebarTopInset - 6
        )

        let firstButton = try XCTUnwrap(nav.button(for: .overview))
        let firstRect = firstButton.convert(firstButton.bounds, to: content)
        XCTAssertGreaterThan(
            distanceFromTop(firstRect), NativeChrome.sidebarTopInset + 24
        )
        XCTAssertEqual(navInContent.minX, 0, accuracy: 1)
    }

    // MARK: - Sidebar collapse and components

    @MainActor
    func testSidebarCollapseKeepsGlassBackdropAndWidths() throws {
        let (controller, window, content, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        window.setContentSize(NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()

        let nav = try XCTUnwrap(controller.navigation)
        let backdrop = try XCTUnwrap(descendants(of: nav, as: LiquidGlassSurfaceView.self).first)
        nav.setSidebarCollapsed(true, animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(nav.frame.width, HistoryNavigation.collapsedWidth, accuracy: 1)
        XCTAssertEqual(backdrop.frame, nav.bounds)
        XCTAssertTrue(nav.button(for: .overview)?.isSelectedItem ?? false)
        XCTAssertEqual(nav.button(for: .overview)?.toolTip, HistorySection.overview.title)

        nav.setSidebarCollapsed(false, animated: false)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(nav.frame.width, HistoryNavigation.expandedWidth, accuracy: 1)
        XCTAssertEqual(nav.button(for: .overview)?.toolTip, HistorySection.overview.toolTipText)
    }

    @MainActor
    func testSharedControlsExposeFocusMasksAndAccessibility() {
        let accent = AccentButton(title: "Reset")
        accent.frame = NSRect(x: 0, y: 0, width: 64, height: 26)
        XCTAssertEqual(accent.focusRingType, .exterior)
        XCTAssertEqual(accent.focusRingMaskBounds, NSRect(x: 1, y: 1, width: 62, height: 24))
        accent.activeStyle = true
        accent.isEnabled = false
        XCTAssertEqual(accent.layer?.borderWidth ?? 0, 0, accuracy: 0.001)

        let chip = FilterChipButton()
        chip.setArtist("Synthetic Artist")
        chip.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        chip.layoutSubtreeIfNeeded()
        XCTAssertEqual(chip.focusRingType, .exterior)
        XCTAssertEqual(chip.accessibilityLabel(), "Clear artist filter: Synthetic Artist")
        XCTAssertEqual(chip.layer?.cornerRadius ?? 0, 12, accuracy: 0.5)

        let nav = HistoryNavigation(store: DashboardStore(rawRows: [
            DashboardRow(date: "2024-01-01", artist: "A", genre: "Pop", milliseconds: 1000)
        ], endDate: try! XCTUnwrap(CivilDate.parseISO("2024-01-01"))))
        let overview = nav.button(for: .overview)
        XCTAssertEqual(overview?.accessibilityRole(), .button)
        XCTAssertEqual(overview?.accessibilityLabel(), "Overview")
        XCTAssertNotNil(overview?.toolTip)
    }

    // MARK: - Appearance adaptation

    private func assertSameColor(
        _ actual: NSColor?, _ expected: NSColor,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let a = actual?.usingColorSpace(.sRGB)
        let e = expected.usingColorSpace(.sRGB)
        XCTAssertNotNil(a, file: file, line: line)
        XCTAssertNotNil(e, file: file, line: line)
        guard let a, let e else { return }
        XCTAssertEqual(a.redComponent, e.redComponent, accuracy: 0.005, file: file, line: line)
        XCTAssertEqual(a.greenComponent, e.greenComponent, accuracy: 0.005, file: file, line: line)
        XCTAssertEqual(a.blueComponent, e.blueComponent, accuracy: 0.005, file: file, line: line)
        XCTAssertEqual(a.alphaComponent, e.alphaComponent, accuracy: 0.005, file: file, line: line)
    }

    func testAdaptiveThemeTokensResolvePerAppearance() {
        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!
        XCTAssertFalse(light.isDarkAppearance)
        XCTAssertTrue(dark.isDarkAppearance)

        let lightSurface = light.resolvedColor(Theme.controlSurface)
        let darkSurface = dark.resolvedColor(Theme.controlSurface)
        XCTAssertNotEqual(lightSurface, darkSurface)
        let lightLum = lightSurface.usingColorSpace(.sRGB)!.brightnessComponent
        let darkLum = darkSurface.usingColorSpace(.sRGB)!.brightnessComponent
        XCTAssertGreaterThan(lightLum, 0.8)
        XCTAssertLessThan(darkLum, 0.35)

        let lightSelection = light.resolvedColor(Theme.sidebarGlassSelected)
        let darkSelection = dark.resolvedColor(Theme.sidebarGlassSelected)
        XCTAssertNotEqual(lightSelection, darkSelection)
        // Glass tint resolves to a concrete adaptive color in each appearance.
        XCTAssertNotEqual(
            light.resolvedColor(Theme.controlGlassTint),
            dark.resolvedColor(Theme.controlGlassTint)
        )
    }

    @MainActor
    func testGlassSurfaceReappliesDynamicColorsOnAppearanceChange() throws {
        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!
        let surface = LiquidGlassSurfaceView(configuration: .init(
            style: .regular,
            cornerRadius: 10,
            tintColor: Theme.controlGlassTint,
            interactive: true,
            fallbackMaterial: .headerView,
            fallbackColor: Theme.controlSurface,
            fallbackBorderColor: Theme.sidebarGlassHover,
            fallbackBorderWidth: 0.75,
            groupingSpacing: 8
        ))
        surface.appearance = light
        surface.applySurface(kind: .solidFallback)
        let lightBackground = try XCTUnwrap(surface.layer?.backgroundColor)
        let lightBorder = try XCTUnwrap(surface.layer?.borderColor)
        let expectedLightBG = light.resolvedCGColor(Theme.controlSurface)
        XCTAssertEqual(lightBackground, expectedLightBG)
        XCTAssertNotEqual(lightBackground, dark.resolvedCGColor(Theme.controlSurface))
        XCTAssertNotEqual(lightBorder, dark.resolvedCGColor(Theme.sidebarGlassHover))

        surface.appearance = dark
        let darkBackground = try XCTUnwrap(surface.layer?.backgroundColor)
        let darkBorder = try XCTUnwrap(surface.layer?.borderColor)
        XCTAssertEqual(darkBackground, dark.resolvedCGColor(Theme.controlSurface))
        XCTAssertEqual(darkBorder, dark.resolvedCGColor(Theme.sidebarGlassHover))

        // Translucent fallback border also re-resolves.
        surface.appearance = light
        surface.applySurface(kind: .translucentFallback)
        XCTAssertEqual(surface.layer?.borderColor, light.resolvedCGColor(Theme.sidebarGlassHover))
        surface.appearance = dark
        XCTAssertEqual(surface.layer?.borderColor, dark.resolvedCGColor(Theme.sidebarGlassHover))

        // Native glass tint is re-resolved for dark instead of keeping the light color.
        if #available(macOS 26.0, *) {
            surface.appearance = light
            surface.applySurface(kind: .glass)
            let glass = try XCTUnwrap(descendants(of: surface, as: NSGlassEffectView.self).first)
            assertSameColor(glass.tintColor, light.resolvedColor(Theme.controlGlassTint))
            surface.appearance = dark
            assertSameColor(glass.tintColor, dark.resolvedColor(Theme.controlGlassTint))
            XCTAssertNotEqual(
                glass.tintColor?.usingColorSpace(.sRGB),
                light.resolvedColor(Theme.controlGlassTint)
            )
        }
    }

    @MainActor
    func testViewAppearanceChangesReapplySnapshots() throws {
        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!

        let card = CardView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        card.appearance = light
        XCTAssertEqual(card.layer?.shadowOpacity ?? 0, Theme.cardShadowOpacity, accuracy: 0.001)
        XCTAssertEqual(card.layer?.backgroundColor, light.resolvedCGColor(Theme.surface))
        card.appearance = dark
        XCTAssertEqual(card.layer?.backgroundColor, dark.resolvedCGColor(Theme.surface))
        XCTAssertEqual(card.layer?.shadowColor, dark.resolvedCGColor(Theme.cardShadowColor))
        XCTAssertGreaterThan(card.layer?.shadowOpacity ?? 0, 0.2)
        XCTAssertEqual(card.layer?.borderColor, dark.resolvedCGColor(Theme.borderSubtle))

        let hairline = HairlineView(axis: .horizontal, color: Theme.sidebarGlassHover)
        hairline.appearance = light
        let lightRule = try XCTUnwrap(hairline.layer?.backgroundColor)
        hairline.appearance = dark
        XCTAssertEqual(hairline.layer?.backgroundColor, dark.resolvedCGColor(Theme.sidebarGlassHover))
        XCTAssertNotEqual(lightRule, hairline.layer?.backgroundColor)

        let layerView = AppearanceAwareLayerView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        layerView.backgroundColorProvider = { Theme.controlSurface }
        layerView.appearance = light
        XCTAssertEqual(layerView.layer?.backgroundColor, light.resolvedCGColor(Theme.controlSurface))
        layerView.appearance = dark
        XCTAssertEqual(layerView.layer?.backgroundColor, dark.resolvedCGColor(Theme.controlSurface))

        let chip = FilterChipButton()
        chip.setArtist("Synthetic Artist")
        chip.appearance = light
        XCTAssertEqual(
            chip.layer?.backgroundColor,
            light.resolvedCGColor(Theme.raspberryTint)
        )
        chip.appearance = dark
        XCTAssertEqual(
            chip.layer?.backgroundColor,
            dark.resolvedCGColor(Theme.raspberryTint)
        )

        let accent = AccentButton(title: "Show all")
        accent.activeStyle = true
        accent.appearance = light
        XCTAssertEqual(accent.layer?.backgroundColor, light.resolvedCGColor(Theme.raspberryTint))
        accent.appearance = dark
        XCTAssertEqual(accent.layer?.backgroundColor, dark.resolvedCGColor(Theme.raspberryTint))
    }

    @MainActor
    func testShellFollowsWindowAppearanceChanges() throws {
        let (controller, window, content, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!
        window.setContentSize(NSSize(width: 900, height: 660))
        window.appearance = light
        content.layoutSubtreeIfNeeded()

        let root = try XCTUnwrap(content as? AppearanceAwareLayerView)
        XCTAssertEqual(root.layer?.backgroundColor, light.resolvedCGColor(Theme.canvas))

        let nav = try XCTUnwrap(controller.navigation)
        let overview = try XCTUnwrap(nav.button(for: .overview))
        XCTAssertTrue(overview.isSelectedItem)
        let lightSelected = try XCTUnwrap(overview.layer?.backgroundColor)
        XCTAssertEqual(lightSelected, light.resolvedCGColor(Theme.sidebarGlassSelected))

        let backdrop = try XCTUnwrap(descendants(of: nav, as: LiquidGlassSurfaceView.self).first)
        if #available(macOS 26.0, *) {
            let glass = try XCTUnwrap(descendants(of: backdrop, as: NSGlassEffectView.self).first)
            assertSameColor(glass.tintColor, light.resolvedColor(Theme.sidebarGlassTint))
        }

        window.appearance = dark
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.layer?.backgroundColor, dark.resolvedCGColor(Theme.canvas))
        XCTAssertEqual(overview.layer?.backgroundColor, dark.resolvedCGColor(Theme.sidebarGlassSelected))
        XCTAssertNotEqual(lightSelected, overview.layer?.backgroundColor)
        if #available(macOS 26.0, *) {
            let glass = try XCTUnwrap(descendants(of: backdrop, as: NSGlassEffectView.self).first)
            assertSameColor(glass.tintColor, dark.resolvedColor(Theme.sidebarGlassTint))
        } else {
            XCTAssertEqual(
                backdrop.installedEffectView?.material,
                .sidebar
            )
        }
    }

    // MARK: - Optional synthetic visual previews

    @MainActor
    func testCaptureSyntheticNativeChromePreviews() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["AM_STATS_PREVIEW_DIR"],
              !outputPath.isEmpty else {
            throw XCTSkip("Set AM_STATS_PREVIEW_DIR to capture native chrome previews.")
        }
        let (controller, window, content, dir) = try makeController()
        defer {
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        let previewAppearance = ProcessInfo.processInfo.environment["AM_STATS_PREVIEW_APPEARANCE"]
        if previewAppearance == "dark" {
            window.appearance = NSAppearance(named: .darkAqua)
        } else if previewAppearance == "light" {
            window.appearance = NSAppearance(named: .aqua)
        }
        let appearanceSuffix = window.appearance?.isDarkAppearance == true ? "-dark" : ""
        let suffix = (LiquidGlassPolicy.environmentForcesFallback() || LiquidGlassPolicy.currentSurfaceKind() == .solidFallback
            ? "fallback"
            : (LiquidGlassPolicy.currentSurfaceKind() == .glass ? "glass" : "vibrancy")) + appearanceSuffix

        func capture(_ name: String, size: NSSize) throws {
            window.setContentSize(size)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            controller.redrawChartsNow()
            let file = outURL.appendingPathComponent("chrome-\(name)-\(Int(size.width))x\(Int(size.height))-\(suffix).png")
            try SnapshotCapture.renderView(content, controller: controller, scale: 2.0, to: file)
        }

        window.orderFrontRegardless()
        content.layoutSubtreeIfNeeded()
        try capture("overview", size: NSSize(width: 1140, height: 854))
        try capture("overview", size: NSSize(width: 900, height: 660))

        // Narrow 708x660 content capture (sidebar expanded leaves 516 for detail).
        let originalMin = window.minSize
        window.minSize = .zero
        try capture("narrow", size: NSSize(width: 708, height: 660))
        window.minSize = originalMin

        // Sidebar collapsed at minimum size.
        controller.toggleSidebar(animated: false)
        try capture("collapsed", size: NSSize(width: 900, height: 660))
        controller.toggleSidebar(animated: false)

        // Artist filter chip + active reset state.
        if let artist = controller.store.snapshot.rankedArtists.first {
            controller.toggleArtist(index: artist.index)
            try capture("filtered", size: NSSize(width: 900, height: 660))
            _ = controller.clearArtistFilter()
        }

        // Keyboard focus on the sidebar collapse control.
        window.makeKey()
        window.makeFirstResponder(controller.navigation.collapseButton)
        controller.navigation.collapseButton.needsDisplay = true
        try capture("focus-collapse", size: NSSize(width: 900, height: 660))
        content.layoutSubtreeIfNeeded()

        window.orderOut(nil)
    }
}
