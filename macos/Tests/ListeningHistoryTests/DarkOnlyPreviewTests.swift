import AppKit
import XCTest
@testable import ListeningHistory

/// Optional synthetic preview harness for Welcome, Import, and Settings surfaces.
/// Set `DARK_ONLY_PREVIEW_DIR` to write 2x PNGs for all three sizes.
final class DarkOnlyPreviewTests: XCTestCase {
    private let sizes = [
        NSSize(width: 1140, height: 854),
        NSSize(width: 900, height: 660),
        NSSize(width: 708, height: 660)
    ]

    @MainActor
    private func render(_ view: NSView, size: NSSize, to url: URL) throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.width, .height]
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            XCTFail("Could not create bitmap for \(url.lastPathComponent)")
            window.orderOut(nil)
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
        window.orderOut(nil)
    }

    @MainActor
    func testCaptureDarkOnlyOnboardingAndSettingsPreviews() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["DARK_ONLY_PREVIEW_DIR"],
              !outputPath.isEmpty else {
            throw XCTSkip("Set DARK_ONLY_PREVIEW_DIR to capture dark-only previews.")
        }
        _ = NSApplication.shared
        let app = NSApp!
        let original = app.appearance
        defer { app.appearance = original }
        DarkAppearance.apply(to: app)

        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        let settingsSuite = "DarkOnlyPreviewTests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: settingsSuite)!
        defer { defaults.removePersistentDomain(forName: settingsSuite) }
        let settings = AppSettings(defaults: defaults)
        let store = DashboardStore.load(path: InsightTestSupport.dashboardFixtureURL.path)
        XCTAssertNil(store.loadError)

        let steps: [ImportView.Step] = [
            .init(id: "dashboard", title: "Dashboard + days", isOptional: false),
            .init(id: "replay", title: "Replay archive", isOptional: false),
            .init(id: "insights", title: "Insights", isOptional: false),
            .init(id: "statistics", title: "Statistics", isOptional: false),
            .init(id: "songs", title: "Song explorer", isOptional: false),
            .init(id: "eras", title: "Listening eras", isOptional: false),
            .init(id: "discovery", title: "Discovery", isOptional: true)
        ]

        for size in sizes {
            let tag = "\(Int(size.width))x\(Int(size.height))"

            let welcome = WelcomeView(frame: NSRect(origin: .zero, size: size))
            try render(welcome, size: size, to: outURL.appendingPathComponent("welcome-\(tag).png"))

            let welcomeError = WelcomeView(frame: NSRect(origin: .zero, size: size))
            welcomeError.setState(.error("Could not open that dashboard snapshot.\nThe file is not valid JSON."))
            try render(welcomeError, size: size, to: outURL.appendingPathComponent("welcome-error-\(tag).png"))

            let importView = ImportView(frame: NSRect(origin: .zero, size: size))
            importView.configure(steps: steps, inputPath: "/Users/demo/Music/Export", dataDir: "/Users/demo/am-stats/analysis/local")
            importView.setStep(ImportProgress(index: 2, total: steps.count, stepID: "replay", stepTitle: "Replay archive", isOptional: false))
            importView.apply(.running(stepIndex: 2, total: steps.count, stepTitle: "Replay archive"))
            try render(importView, size: size, to: outURL.appendingPathComponent("import-running-\(tag).png"))

            let importFailed = ImportView(frame: NSRect(origin: .zero, size: size))
            importFailed.configure(steps: steps, inputPath: "/Users/demo/Music/Export", dataDir: "/Users/demo/am-stats/analysis/local")
            importFailed.setStep(ImportProgress(index: 1, total: steps.count, stepID: "replay", stepTitle: "Replay archive", isOptional: true))
            importFailed.apply(.failed(message: "The Replay archive step failed.", details: "Replay archive could not be generated (exit 1)."))
            try render(importFailed, size: size, to: outURL.appendingPathComponent("import-failed-\(tag).png"))

            let controller = SettingsWindowController(store: store, settings: settings)
            let window = try XCTUnwrap(controller.window)
            XCTAssertEqual(window.appearance?.name, .darkAqua)
            window.setContentSize(size)
            for section in SettingsSection.allCases {
                controller.selectSection(section)
                window.setContentSize(size)
                let content = try XCTUnwrap(window.contentView)
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
                content.cacheDisplay(in: content.bounds, to: rep)
                let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try data.write(to: outURL.appendingPathComponent("settings-\(section.rawValue)-\(tag).png"), options: .atomic)
            }
            window.orderOut(nil)
        }
    }
}
