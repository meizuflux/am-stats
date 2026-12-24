import AppKit
import XCTest
@testable import ListeningHistory

@MainActor
final class StatePresentationTests: XCTestCase {
    private func host(_ view: NSView, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        return window
    }

    private func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { descendants(of: $0) }
    }

    func testUnifiedMissingStatesShareGrammarAndAccessibility() throws {
        let insight = InsightMissingStateView(
            title: "Insights need Replay data",
            message: "Generate the Replay archive beside dashboard.json. Run this from the repository root:"
        )
        let replay = InsightMissingStateView(
            title: "Replay archive not found",
            message: "Build the historical Replay archive beside dashboard.json. Run this from the repository root:",
            symbolName: "play.circle",
            style: .ink
        )
        let discovery = DiscoveryMissingStateView(title: "Discovery not found", message: "Place discovery.json beside dashboard.json.")
        let library = LibraryMissingStateView(title: "Library insights not found", message: "Place library_insights.json beside dashboard.json.")
        let statistics = StatisticsMissingStateView(title: "Statistics not found", message: "Place statistics.json beside dashboard.json.")

        var hostedWindows: [NSWindow] = []
        for view in [insight, replay, discovery, library, statistics] as [NSView] {
            let window = host(view, size: NSSize(width: 708, height: 660))
            hostedWindows.append(window)
        }
        defer { hostedWindows.forEach { $0.close() } }

        // Sibling pages: Insights and Replay share surface, icon grammar and command block.
        XCTAssertEqual(insight.panel.card.cornerRadius, StatePresentation.cardRadius)
        XCTAssertEqual(replay.panel.card.cornerRadius, StatePresentation.cardRadius)
        XCTAssertEqual(insight.panel.card.fillColor, replay.panel.card.fillColor)
        XCTAssertEqual(insight.panel.card.borderColor, replay.panel.card.borderColor)
        XCTAssertEqual(insight.panel.card.borderWidth, replay.panel.card.borderWidth)
        XCTAssertEqual(insight.panel.iconWell.layer?.cornerRadius, replay.panel.iconWell.layer?.cornerRadius)
        XCTAssertEqual(insight.panel.promptLabel.textColor, replay.panel.promptLabel.textColor)
        XCTAssertEqual(insight.panel.promptLabel.font, replay.panel.promptLabel.font)
        XCTAssertEqual(insight.panel.commandLabel.font, replay.panel.commandLabel.font)
        XCTAssertEqual(insight.panel.commandLabel.textColor, replay.panel.commandLabel.textColor)
        XCTAssertEqual(insight.panel.badge.text, StatePresentation.privacyBadge)
        XCTAssertEqual(replay.panel.badge.text, StatePresentation.privacyBadge)

        // Commands and paths
        XCTAssertEqual(insight.commandLabel.stringValue, "just replay")
        XCTAssertEqual(replay.commandLabel.stringValue, "just replay")
        XCTAssertEqual(discovery.commandLabel.stringValue, "just discovery")
        XCTAssertEqual(library.commandLabel.stringValue, "just library-insights")
        XCTAssertEqual(statistics.pathLabel.stringValue, "analysis/local/statistics.json")
        XCTAssertTrue(statistics.pathLabel.isSelectable)
        XCTAssertEqual(insight.commandLabel.accessibilityLabel(), "Run just replay")
        XCTAssertEqual(statistics.pathLabel.accessibilityLabel(), "Expected path analysis/local/statistics.json")

        // Every missing state exposes a copy button with feedback.
        XCTAssertNotNil(insight.panel.copyButton)
        XCTAssertNotNil(replay.panel.copyButton)
        XCTAssertNotNil(discovery.panel.copyButton)
        XCTAssertNotNil(library.panel.copyButton)
        XCTAssertNotNil(statistics.panel.copyButton)

        // Accessibility
        XCTAssertTrue(insight.isAccessibilityElement())
        XCTAssertEqual(insight.accessibilityRole(), .group)
        XCTAssertEqual(insight.accessibilityLabel(), "Insights need Replay data. Generate the Replay archive beside dashboard.json. Run this from the repository root:")
        XCTAssertEqual(library.accessibilityLabel(), "Library unavailable")
        XCTAssertEqual(statistics.accessibilityLabel(), "Statistics unavailable")
        XCTAssertEqual(discovery.commandLabel.accessibilityLabel(), "Run just discovery")
        XCTAssertEqual(library.commandLabel.accessibilityLabel(), "Run just library-insights")
    }

    func testCopyButtonCopiesAndShowsFeedback() {
        let button = StateCopyButton(textToCopy: "just replay", accessibilityLabel: "Copy replay command")
        button.copyText()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "just replay")
        XCTAssertTrue(button.isShowingCopied)
        XCTAssertEqual(button.attributedTitle.string, "Copied")
        XCTAssertEqual(button.accessibilityLabel(), "Copied")
        button.resetCopyFeedback()
        XCTAssertFalse(button.isShowingCopied)
        XCTAssertEqual(button.attributedTitle.string, "Copy")
        XCTAssertEqual(button.accessibilityLabel(), "Copy replay command")
    }

    func testCompactLayoutIsScrollSafeWithoutClipping() throws {
        let sizes = [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660),
            NSSize(width: 360, height: 260)
        ]
        for size in sizes {
            let panel = StatePanelView(
                title: "Library insights not found",
                message: "Place the private library_insights.json (schema version 1) beside dashboard.json, then reopen this section. It must include complete summary, additions, playlists, favorites, activity and listening fields. Run this from the repository root:",
                symbolName: "books.vertical",
                commandText: "just library-insights",
                prompt: "$",
                copyAccessibilityLabel: "Copy library insights command"
            )
            let window = host(panel, size: size)
            defer { window.close() }
            panel.layoutSubtreeIfNeeded()
            XCTAssertFalse(panel.hasAmbiguousLayout, "Ambiguous layout at \(size)")
            XCTAssertFalse(panel.card.hasAmbiguousLayout, "Ambiguous card layout at \(size)")
            XCTAssertGreaterThan(panel.card.frame.width, 0, "Zero-width card at \(size)")
            XCTAssertLessThanOrEqual(panel.card.frame.width, StatePresentation.cardMaxWidth + 0.5)
            XCTAssertGreaterThanOrEqual(panel.documentView.frame.height, panel.scrollView.contentView.bounds.height - 0.5)
            XCTAssertGreaterThanOrEqual(panel.documentView.frame.height, panel.card.frame.height + StatePresentation.cardVerticalMargin * 2 - 1)
            XCTAssertGreaterThanOrEqual(panel.card.frame.minX, StatePresentation.cardHorizontalMargin - 1)
            XCTAssertLessThanOrEqual(panel.card.frame.maxX, panel.documentView.frame.width - StatePresentation.cardHorizontalMargin + 1)
            // Wrapping labels must keep their full content height, never truncate.
            XCTAssertGreaterThan(panel.titleLabel.frame.height, 0)
            XCTAssertGreaterThan(panel.detailLabel.frame.height, 0)
            XCTAssertGreaterThanOrEqual(panel.detailLabel.frame.height, panel.detailLabel.intrinsicContentSize.height - 2)
            XCTAssertGreaterThanOrEqual(panel.card.frame.height, panel.commandBox.frame.height)
        }
    }

    func testInlinePanelMatchesCardWidthAndShowsActions() throws {
        var triggered = 0
        let panel = StatePanelView(
            title: "No ranked insights for Dec 2023",
            message: "Browse another period or open Replay for this period to explore its recorded listening history.",
            symbolName: "chart.line.uptrend.xyaxis",
            commandText: "",
            prompt: nil,
            actions: [
                StatePanelAction(title: "Open Replay", symbolName: "play.fill", style: .secondary) { triggered += 1 },
                StatePanelAction(title: "Show all signals", style: .quiet) { triggered += 1 }
            ],
            presentation: .inline
        )
        let window = host(panel, size: NSSize(width: 600, height: 600))
        defer { window.close() }
        panel.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.actionButtons.count, 2)
        XCTAssertEqual(panel.card.frame, panel.bounds)
        panel.actionButtons[0].performClick(nil)
        XCTAssertEqual(triggered, 1)
    }

    // MARK: - Synthetic previews

    func testCaptureCohesionPreviews() throws {
        guard let outputPath = ProcessInfo.processInfo.environment["UI_COHESION_PREVIEW_DIR"], !outputPath.isEmpty else {
            throw XCTSkip("Set UI_COHESION_PREVIEW_DIR to capture cohesion previews.")
        }
        _ = NSApplication.shared
        DarkAppearance.apply(to: NSApp!)
        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        let sizes = [
            NSSize(width: 1140, height: 854),
            NSSize(width: 900, height: 660),
            NSSize(width: 708, height: 660)
        ]

        // Synthetic fixture containing only dashboard.json so every optional
        // handoff shows its missing state.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cohesion-preview-\(UUID().uuidString)", isDirectory: true)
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
        controller.prepareForScreenshotCapture()
        let content = try XCTUnwrap(window.contentView)

        let sections: [(HistorySection, String)] = [
            (.insights, "insights-missing"),
            (.replay, "replay-missing"),
            (.statistics, "statistics-missing"),
            (.discovery, "discovery-missing"),
            (.library, "library-missing")
        ]
        for (section, name) in sections {
            content.layoutSubtreeIfNeeded()
            controller.navigation.select(section)
            content.layoutSubtreeIfNeeded()
            for (index, size) in sizes.enumerated() {
                window.setContentSize(size)
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                let suffix = ["1140x854", "900x660", "708x660"][index]
                let url = outURL.appendingPathComponent("\(name)-\(suffix).png")
                try SnapshotCapture.renderView(content, controller: controller, scale: 2.0, to: url)
            }
        }

        // Settings window with custom dark tab bar across sections and sizes.
        let settingsSuite = "StatePresentationTests.settings.\(UUID().uuidString)"
        let settingsDefaults = UserDefaults(suiteName: settingsSuite)!
        defer { settingsDefaults.removePersistentDomain(forName: settingsSuite) }
        let appSettings = AppSettings(defaults: settingsDefaults)
        let settingsController = SettingsWindowController(store: store, settings: appSettings)
        let settingsWindow = try XCTUnwrap(settingsController.window)
        defer { settingsWindow.close() }
        let settingsSizes: [(NSSize, String)] = [
            (NSSize(width: 1140, height: 854), "1140x854"),
            (NSSize(width: 900, height: 660), "900x660"),
            (NSSize(width: 708, height: 660), "708x660"),
            (NSSize(width: 560, height: 420), "560x420")
        ]
        for section in SettingsSection.allCases {
            settingsController.selectSection(section)
            for (size, suffix) in settingsSizes {
                settingsWindow.setContentSize(size)
                let content = try XCTUnwrap(settingsWindow.contentView)
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                let name = "settings-\(section.rawValue)-\(suffix).png"
                try png.write(to: outURL.appendingPathComponent(name), options: .atomic)
            }
        }

        // Song Explorer missing handoff as a standalone surface.
        for (index, size) in sizes.enumerated() {
            let explorer = SongExplorerView(archive: nil, sourcePath: dir.path)
            let win = host(explorer, size: size)
            defer { win.close() }
            explorer.layoutSubtreeIfNeeded()
            explorer.displayIfNeeded()
            let rep = try XCTUnwrap(explorer.bitmapImageRepForCachingDisplay(in: explorer.bounds))
            explorer.cacheDisplay(in: explorer.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            let suffix = ["1140x854", "900x660", "708x660"][index]
            try png.write(to: outURL.appendingPathComponent("songs-missing-\(suffix).png"), options: .atomic)
        }
    }
}
