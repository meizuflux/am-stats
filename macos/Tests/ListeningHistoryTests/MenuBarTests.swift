import AppKit
import XCTest
@testable import ListeningHistory

final class MenuBarTests: XCTestCase {
    @MainActor
    private func buildMenus() -> (MainMenuBuildResult, AppDelegate) {
        _ = NSApplication.shared
        let delegate = AppDelegate(options: LaunchOptions(args: ["ListeningHistory"]))
        let recent = NSMenu(title: "Open Recent")
        let result = MainMenuBuilder.build(recentMenu: recent, target: delegate)
        return (result, delegate)
    }

    @MainActor
    private func menu(named title: String, in result: MainMenuBuildResult) throws -> NSMenu {
        let item = try XCTUnwrap(result.mainMenu.items.first { $0.title == title }, "Missing menu \(title)")
        return try XCTUnwrap(item.submenu)
    }

    @MainActor
    private func allItems(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item -> [NSMenuItem] in
            if let submenu = item.submenu {
                return [item] + allItems(in: submenu)
            }
            return [item]
        }
    }

    @MainActor
    func testTopLevelMenuStructure() {
        let (result, delegate) = buildMenus()
        _ = delegate
        let titles = result.mainMenu.items.map(\.title)
        XCTAssertEqual(titles, ["Listening History", "File", "Edit", "Time Range", "View", "Go", "Window", "Help"])
        for item in result.mainMenu.items {
            XCTAssertNotNil(item.submenu, "Top-level item \(item.title) must own a submenu")
        }
    }

    @MainActor
    func testAppMenuHasNativeEssentialsAndNoAppearanceItems() throws {
        let (result, delegate) = buildMenus()
        _ = delegate
        let app = try menu(named: "Listening History", in: result)
        let titles = app.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, [
            "About Listening History",
            "Settings…",
            "Services",
            "Hide Listening History",
            "Hide Others",
            "Show All",
            "Quit Listening History"
        ])

        let about = try XCTUnwrap(app.items.first { $0.title == "About Listening History" })
        XCTAssertEqual(about.action, #selector(AppDelegate.showAbout(_:)))
        XCTAssertTrue(about.target is AppDelegate)

        let settings = try XCTUnwrap(app.items.first { $0.title == "Settings…" })
        XCTAssertEqual(settings.action, #selector(AppDelegate.showSettings(_:)))
        XCTAssertEqual(settings.keyEquivalent, ",")
        XCTAssertEqual(settings.keyEquivalentModifierMask, [.command])

        let services = try XCTUnwrap(app.items.first { $0.title == "Services" })
        XCTAssertNotNil(services.submenu)

        let hideOthers = try XCTUnwrap(app.items.first { $0.title == "Hide Others" })
        XCTAssertEqual(hideOthers.action, #selector(NSApplication.hideOtherApplications(_:)))
        XCTAssertEqual(hideOthers.keyEquivalent, "h")
        XCTAssertEqual(hideOthers.keyEquivalentModifierMask, [.command, .option])

        let quit = try XCTUnwrap(app.items.first { $0.title == "Quit Listening History" })
        XCTAssertEqual(quit.action, #selector(NSApplication.terminate(_:)))
        XCTAssertEqual(quit.keyEquivalent, "q")

        let allTitles = allItems(in: app).map(\.title)
        XCTAssertFalse(allTitles.contains { $0.localizedCaseInsensitiveContains("appearance") })
    }

    @MainActor
    func testFileMenuKeepsExistingItemsAndAddsCloseWindow() throws {
        let (result, delegate) = buildMenus()
        _ = delegate
        let file = try menu(named: "File", in: result)
        let titles = file.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, [
            "Import Export Folder…",
            "Open Snapshot…",
            "Open Recent",
            "Close Window",
            "Reveal Data Folder"
        ])

        let importItem = try XCTUnwrap(file.items.first { $0.title == "Import Export Folder…" })
        XCTAssertEqual(importItem.action, #selector(AppDelegate.importExportFolder(_:)))
        XCTAssertEqual(importItem.keyEquivalent, "i")
        XCTAssertTrue(importItem.target is AppDelegate)

        let open = try XCTUnwrap(file.items.first { $0.title == "Open Snapshot…" })
        XCTAssertEqual(open.action, #selector(AppDelegate.openSnapshot(_:)))
        XCTAssertEqual(open.keyEquivalent, "o")

        let close = try XCTUnwrap(file.items.first { $0.title == "Close Window" })
        XCTAssertEqual(close.action, #selector(NSWindow.performClose(_:)))
        XCTAssertEqual(close.keyEquivalent, "w")
        XCTAssertEqual(close.keyEquivalentModifierMask, [.command])
        XCTAssertNil(close.target)

        let reveal = try XCTUnwrap(file.items.first { $0.title == "Reveal Data Folder" })
        XCTAssertEqual(reveal.action, #selector(AppDelegate.revealDataFolder(_:)))
        XCTAssertTrue(reveal.target is AppDelegate)

        let recent = try XCTUnwrap(file.items.first { $0.title == "Open Recent" })
        XCTAssertTrue(recent.submenu === result.recentMenu)
        XCTAssertNotNil(recent.submenu)
    }

    @MainActor
    func testEditMenuUsesStandardResponderSelectors() throws {
        let (result, delegate) = buildMenus()
        _ = delegate
        let edit = try menu(named: "Edit", in: result)

        let expected: [(title: String, action: Selector, key: String, modifiers: NSEvent.ModifierFlags)] = [
            ("Undo", Selector(("undo:")), "z", [.command]),
            ("Redo", Selector(("redo:")), "z", [.command, .shift]),
            ("Cut", #selector(NSText.cut(_:)), "x", [.command]),
            ("Copy", #selector(NSText.copy(_:)), "c", [.command]),
            ("Paste", #selector(NSText.paste(_:)), "v", [.command]),
            ("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
            ("Delete", #selector(NSText.delete(_:)), "", []),
            ("Select All", #selector(NSText.selectAll(_:)), "a", [.command])
        ]

        for spec in expected {
            let item = try XCTUnwrap(edit.items.first { $0.title == spec.title }, "Missing Edit item \(spec.title)")
            XCTAssertEqual(item.action, spec.action, "Unexpected action for \(spec.title)")
            XCTAssertEqual(item.keyEquivalent, spec.key, "Unexpected key for \(spec.title)")
            if !spec.key.isEmpty {
                XCTAssertEqual(item.keyEquivalentModifierMask, spec.modifiers, "Unexpected modifiers for \(spec.title)")
            }
            XCTAssertNil(item.target, "\(spec.title) should validate through the responder chain")
        }
    }

    @MainActor
    func testViewMenuAndGoMenuSections() throws {
        let (result, delegate) = buildMenus()
        let view = try menu(named: "View", in: result)

        let sidebar = try XCTUnwrap(view.items.first { $0.title == "Toggle Sidebar" })
        XCTAssertEqual(sidebar.action, #selector(AppDelegate.toggleSidebar))
        XCTAssertEqual(sidebar.keyEquivalent, "\\")
        XCTAssertEqual(sidebar.keyEquivalentModifierMask, [.command])

        let fullScreen = try XCTUnwrap(view.items.first { $0.title == "Enter Full Screen" })
        XCTAssertEqual(fullScreen.action, #selector(NSWindow.toggleFullScreen(_:)))
        XCTAssertEqual(fullScreen.keyEquivalent, "f")
        XCTAssertEqual(fullScreen.keyEquivalentModifierMask, [.command, .control])
        XCTAssertNil(fullScreen.target)

        let go = try menu(named: "Go", in: result)
        XCTAssertEqual(go.items.first { $0.title == "Back" }?.keyEquivalent, "[")
        XCTAssertEqual(go.items.first { $0.title == "Forward" }?.keyEquivalent, "]")

        let activeSections: [(HistorySection, String)] = [
            (.overview, "1"), (.years, "2"), (.songs, "7"),
            (.artists, ""), (.albums, ""), (.library, "9")
        ]
        for (section, key) in activeSections {
            let item = try XCTUnwrap(go.items.first { $0.title == section.title }, "Missing section \(section.title)")
            XCTAssertTrue(item.isEnabled, "\(section.title) should be enabled")
            XCTAssertEqual(item.action, #selector(AppDelegate.navigateToSection(_:)))
            XCTAssertEqual(item.tag, section.rawValue)
            XCTAssertEqual(item.keyEquivalent, key)
            if !key.isEmpty {
                XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
            }
            XCTAssertTrue(item.target is AppDelegate)
            XCTAssertTrue(delegate.responds(to: #selector(AppDelegate.navigateToSection(_:))))
        }

        let wipSections: [(HistorySection, String)] = [
            (.eras, "Timeline"), (.discovery, "Discovery"),
            (.insights, "Insights"), (.replay, "Replay")
        ]
        for (section, title) in wipSections {
            let item = try XCTUnwrap(go.items.first { $0.title == title }, "Missing WIP section \(title)")
            XCTAssertFalse(item.isEnabled, "\(title) should be disabled while WIP")
            XCTAssertTrue(item.toolTip?.contains("WIP") == true, "\(title) should advertise WIP in its tooltip")
            XCTAssertEqual(item.tag, section.rawValue)
            XCTAssertEqual(item.keyEquivalent, "")
        }

        let range = try menu(named: "Time Range", in: result)
        let rangeTitles = range.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(rangeTitles, ["Last 7 Days", "Last 30 Days", "Last 90 Days", "All Time", "Reset View"])
        XCTAssertEqual(range.items.first { $0.title == "Last 7 Days" }?.keyEquivalent, "1")
        XCTAssertEqual(range.items.first { $0.title == "All Time" }?.keyEquivalent, "4")
        XCTAssertEqual(range.items.first { $0.title == "Reset View" }?.keyEquivalent, "0")
        XCTAssertTrue(result.resetMenuItem === range.items.first { $0.title == "Reset View" })
        XCTAssertFalse(result.resetMenuItem.isEnabled)
    }

    @MainActor
    func testWindowMenuContainsStandardItems() throws {
        let (result, delegate) = buildMenus()
        _ = delegate
        let window = try menu(named: "Window", in: result)
        let titles = window.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["Minimize", "Zoom", "Bring All to Front"])

        let minimize = try XCTUnwrap(window.items.first { $0.title == "Minimize" })
        XCTAssertEqual(minimize.action, #selector(NSWindow.performMiniaturize(_:)))
        XCTAssertEqual(minimize.keyEquivalent, "m")
        XCTAssertNil(minimize.target)

        let zoom = try XCTUnwrap(window.items.first { $0.title == "Zoom" })
        XCTAssertEqual(zoom.action, #selector(NSWindow.performZoom(_:)))

        let front = try XCTUnwrap(window.items.first { $0.title == "Bring All to Front" })
        XCTAssertEqual(front.action, #selector(NSApplication.arrangeInFront(_:)))
        XCTAssertNil(front.target)
    }

    @MainActor
    func testHelpMenuIsLocalOnly() throws {
        let (result, delegate) = buildMenus()
        let help = try menu(named: "Help", in: result)
        let titles = help.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["Listening History Help", "Privacy & Data", "Reveal README"])

        let quickStart = try XCTUnwrap(help.items.first { $0.title == "Listening History Help" })
        XCTAssertEqual(quickStart.action, #selector(AppDelegate.showQuickStart(_:)))
        XCTAssertTrue(delegate.responds(to: #selector(AppDelegate.showQuickStart(_:))))

        let privacy = try XCTUnwrap(help.items.first { $0.title == "Privacy & Data" })
        XCTAssertEqual(privacy.action, #selector(AppDelegate.showPrivacy(_:)))
        XCTAssertTrue(delegate.responds(to: #selector(AppDelegate.showPrivacy(_:))))

        let readme = try XCTUnwrap(help.items.first { $0.title == "Reveal README" })
        XCTAssertEqual(readme.action, #selector(AppDelegate.revealReadme(_:)))
        XCTAssertTrue(delegate.responds(to: #selector(AppDelegate.revealReadme(_:))))

        XCTAssertTrue(MenuContent.quickStartBody.contains("macos/run.command --input temp"))
        XCTAssertTrue(MenuContent.quickStartBody.contains("just demo"))
        XCTAssertTrue(MenuContent.quickStartBody.contains("⌘I"))
        XCTAssertTrue(MenuContent.quickStartBody.contains("⇧⌘1–⇧⌘9"))
        XCTAssertFalse(MenuContent.quickStartBody.contains("http"))
        XCTAssertTrue(MenuContent.privacyBody.localizedCaseInsensitiveContains("local"))
        XCTAssertTrue(MenuContent.privacyBody.contains("no network calls are made during imports"))
        XCTAssertTrue(MenuContent.privacyBody.contains("itunes.apple.com"))
        XCTAssertTrue(MenuContent.privacyBody.contains("mzstatic.com"))
        XCTAssertTrue(MenuContent.privacyBody.contains("UV_OFFLINE=1"))
        XCTAssertFalse(MenuContent.privacyBody.contains("http"))
    }

    @MainActor
    func testAboutPanelOptionsContainIdentityAndPrivacy() throws {
        let version = "1.0"
        let icon = NSImage(size: NSSize(width: 128, height: 128))
        let options = AboutPanelContent.options(version: version, build: "7", icon: icon)
        XCTAssertEqual(options[.applicationName] as? String, "Listening History")
        XCTAssertEqual(options[.applicationVersion] as? String, version)
        XCTAssertEqual(options[.version] as? String, "7")
        XCTAssertTrue(options[.applicationIcon] as? NSImage === icon)

        let credits = try XCTUnwrap(options[.credits] as? NSAttributedString)
        XCTAssertTrue(credits.string.contains("Local-only listening analysis"))
        XCTAssertTrue(credits.string.contains("No tracking"))
        XCTAssertTrue(credits.string.contains("Optional displayed-item Apple artwork lookup"))
        XCTAssertTrue(credits.string.contains(MenuContent.copyright))
        XCTAssertTrue(credits.string.contains(version))

        let noIcon = AboutPanelContent.options(version: version, icon: nil)
        XCTAssertNil(noIcon[.applicationIcon])
        XCTAssertEqual(noIcon[.applicationName] as? String, "Listening History")
    }

    @MainActor
    func testAllMenuItemsHaveResolvableActions() {
        let (result, delegate) = buildMenus()
        _ = delegate
        for item in allItems(in: result.mainMenu) {
            if item.isSeparatorItem { continue }
            if item.submenu != nil { continue }
            XCTAssertNotNil(item.action, "Menu item \(item.title) has no action")
            if let target = item.target as? NSObject, let action = item.action {
                XCTAssertTrue(target.responds(to: action), "Target does not respond to \(item.title)")
            }
        }
    }

    func testAppIconResourceIsValidICNS() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let iconURL = repoRoot
            .appendingPathComponent("Resources/AppIcon.icns")
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconURL.path), "Missing \(iconURL.path)")
        let data = try Data(contentsOf: iconURL)
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "icns")
        XCTAssertGreaterThan(data.count, 10_000)
        let image = NSImage(contentsOf: iconURL)
        XCTAssertNotNil(image)
        XCTAssertGreaterThan(image?.size.width ?? 0, 0)
        XCTAssertFalse(image?.representations.isEmpty ?? true)

        let pngURL = repoRoot
            .appendingPathComponent("Resources/AppIcon-512.png")
        XCTAssertNotNil(NSImage(contentsOf: pngURL))
    }
}
