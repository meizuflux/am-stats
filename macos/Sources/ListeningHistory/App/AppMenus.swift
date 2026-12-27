import AppKit

// MARK: - Pure menu / help content

enum MenuContent {
    static let appName = "Listening History"
    static let appVersionFallback = "1.0"
    static let appBuildFallback = "1"
    static let copyright = "© 2026 Listening History"
    static let privacyLine = "Local-only listening analysis. No tracking. Optional displayed-item Apple artwork lookup."

    static let quickStartTitle = "Quick Start"
    static let quickStartBody = """
    Import an Apple Music export folder:
    • File → Import Export Folder… (⌘I), or
    • from the repository: macos/run.command --input temp

    No export handy? Run `just demo` in the repository, then open:
    analysis/local/demo/data/listening.duckdb

    Shortcuts:
    • ⌘1–⌘4: last 7 / 30 / 90 days / All Time
    • ⌘0: reset range, filter, and day selection
    • ⇧⌘1–⇧⌘9: jump between sections
    • ⌘F: find an artist (Overview)
    • ⌘\\: toggle sidebar
    • ⌘, : Settings

    Listening History reads only local files you choose and keeps everything on this Mac.
    """

    static let privacyTitle = "Privacy & Data"
    static let privacyBody = """
    Listening History analyzes your listening data locally. It reads the listening.duckdb database and optional sibling JSON files you point it at, plus your export folder while importing.

    No analytics, no tracking, no accounts, and no network calls are made during imports, tests, headless checks, or captures. The import pipeline runs offline with UV_OFFLINE=1.

    If "Fetch missing artwork from Apple" is on (adjustable in Welcome, Import, and Settings → Privacy), only displayed items missing local art send their numeric Apple Music catalog ID to Apple (itunes.apple.com) and download covers from Apple’s CDN (mzstatic.com). No titles, artists, albums, or bulk lists are sent.

    Discovery runs locally; it only needs the optional ML extra. Separate repository analysis recipes such as itunes-fetch may use the network only when you explicitly run them yourself.

    Data stays under the repository's analysis/local folder (or the --data-dir you choose). Nothing is uploaded.
    """
}

struct AboutPanelContent {
    static func credits(version: String) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: "Version \(version)\n",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        text.append(NSAttributedString(
            string: MenuContent.privacyLine,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        ))
        text.append(NSAttributedString(
            string: "\n\(MenuContent.copyright)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.tertiaryLabelColor
            ]
        ))
        return text
    }

    static func options(version: String, build: String = MenuContent.appBuildFallback, icon: NSImage?) -> [NSApplication.AboutPanelOptionKey: Any] {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: MenuContent.appName,
            .applicationVersion: version,
            .version: build,
            .credits: credits(version: version)
        ]
        if let icon {
            options[.applicationIcon] = icon
        }
        return options
    }
}

struct SectionMenuSpec {
    let section: HistorySection
    let keyEquivalent: String

    static let shortcutBySection: [HistorySection: String] = [
        .overview: "1",
        .years: "2",
        .eras: "3",
        .insights: "4",
        .replay: "5",
        .statistics: "6",
        .songs: "7",
        .discovery: "8",
        .library: "9"
    ]

    /// Single ordered list matching the sidebar destinations.
    static let all: [SectionMenuSpec] = HistorySection.sidebarOrder.map {
        SectionMenuSpec(section: $0, keyEquivalent: shortcutBySection[$0] ?? "")
    }

    /// Deep destinations kept reachable via Go menu and existing shortcuts.
    static let secondary: [SectionMenuSpec] = [
        SectionMenuSpec(section: .statistics, keyEquivalent: shortcutBySection[.statistics] ?? "")
    ]
}

// MARK: - Main menu builder

struct MainMenuBuildResult {
    let mainMenu: NSMenu
    let windowMenu: NSMenu
    let servicesMenu: NSMenu
    let helpMenu: NSMenu
    let resetMenuItem: NSMenuItem
    let recentMenu: NSMenu
}

@MainActor
enum MainMenuBuilder {
    static let shiftCommand: NSEvent.ModifierFlags = [.command, .shift]
    static let optionShiftCommand: NSEvent.ModifierFlags = [.command, .option, .shift]
    static let controlCommand: NSEvent.ModifierFlags = [.command, .control]

    static func makeItem(
        _ title: String,
        action: Selector?,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [.command],
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty {
            item.keyEquivalentModifierMask = modifiers
        }
        item.target = target
        return item
    }

    static func build(recentMenu: NSMenu, target: AnyObject) -> MainMenuBuildResult {
        let appName = MenuContent.appName
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem(title: appName, action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: appName)
        let aboutItem = makeItem("About \(appName)", action: #selector(AppDelegate.showAbout(_:)), target: target)
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        let settingsItem = makeItem("Settings…", action: #selector(AppDelegate.showSettings(_:)), key: ",", target: target)
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let servicesMenu = NSMenu(title: "Services")
        let servicesItem = makeItem("Services", action: nil)
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("Hide \(appName)", action: #selector(NSApplication.hide(_:)), key: "h"))
        appMenu.addItem(makeItem("Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option]))
        appMenu.addItem(makeItem("Show All", action: #selector(NSApplication.unhideAllApplications(_:))))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("Quit \(appName)", action: #selector(NSApplication.terminate(_:)), key: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenuItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(makeItem("Import Export Folder…", action: #selector(AppDelegate.importExportFolder(_:)), key: "i", target: target))
        fileMenu.addItem(makeItem("Open Snapshot…", action: #selector(AppDelegate.openSnapshot(_:)), key: "o", target: target))
        fileMenu.addItem(.separator())
        let recentItem = makeItem("Open Recent", action: nil)
        recentItem.submenu = recentMenu
        fileMenu.addItem(recentItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("Close Window", action: #selector(NSWindow.performClose(_:)), key: "w"))
        fileMenu.addItem(makeItem("Reveal Data Folder", action: #selector(AppDelegate.revealDataFolder(_:)), target: target))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (nil targets so text fields, search fields, and settings validate through the responder chain)
        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(makeItem("Undo", action: Selector(("undo:")), key: "z"))
        editMenu.addItem(makeItem("Redo", action: Selector(("redo:")), key: "z", modifiers: shiftCommand))
        editMenu.addItem(.separator())
        editMenu.addItem(makeItem("Cut", action: #selector(NSText.cut(_:)), key: "x"))
        editMenu.addItem(makeItem("Copy", action: #selector(NSText.copy(_:)), key: "c"))
        editMenu.addItem(makeItem("Paste", action: #selector(NSText.paste(_:)), key: "v"))
        editMenu.addItem(makeItem("Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), key: "v", modifiers: optionShiftCommand))
        editMenu.addItem(makeItem("Delete", action: #selector(NSText.delete(_:))))
        editMenu.addItem(.separator())
        editMenu.addItem(makeItem("Select All", action: #selector(NSText.selectAll(_:)), key: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Time Range menu (window also handles Cmd+1/2/3/4 directly)
        let rangeMenuItem = NSMenuItem(title: "Time Range", action: nil, keyEquivalent: "")
        let rangeMenu = NSMenu(title: "Time Range")
        rangeMenu.addItem(makeItem("Last 7 Days", action: #selector(AppDelegate.select7Days), key: "1", target: target))
        rangeMenu.addItem(makeItem("Last 30 Days", action: #selector(AppDelegate.select30Days), key: "2", target: target))
        rangeMenu.addItem(makeItem("Last 90 Days", action: #selector(AppDelegate.select90Days), key: "3", target: target))
        rangeMenu.addItem(makeItem("All Time", action: #selector(AppDelegate.selectAllTime), key: "4", target: target))
        rangeMenu.addItem(.separator())
        let resetItem = makeItem("Reset View", action: #selector(AppDelegate.resetView), key: "0", target: target)
        resetItem.isEnabled = false
        rangeMenu.addItem(resetItem)
        rangeMenuItem.submenu = rangeMenu
        mainMenu.addItem(rangeMenuItem)

        // View menu
        let viewMenuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(makeItem("Toggle Sidebar", action: #selector(AppDelegate.toggleSidebar), key: "\\", target: target))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: controlCommand))
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Go menu (shares the exact ordered destination list with the sidebar)
        let goMenuItem = NSMenuItem(title: "Go", action: nil, keyEquivalent: "")
        let goMenu = NSMenu(title: "Go")
        goMenu.addItem(makeItem("Back", action: #selector(AppDelegate.navigateBack(_:)), key: "[", target: target))
        goMenu.addItem(makeItem("Forward", action: #selector(AppDelegate.navigateForward(_:)), key: "]", target: target))
        goMenu.addItem(.separator())
        for spec in SectionMenuSpec.all {
            let item = makeItem(
                spec.section.title,
                action: #selector(AppDelegate.navigateToSection(_:)),
                key: spec.section.isWorkInProgress ? "" : spec.keyEquivalent,
                modifiers: shiftCommand,
                target: target
            )
            item.tag = spec.section.rawValue
            if spec.section.isWorkInProgress {
                item.isEnabled = false
                item.toolTip = "WIP"
            }
            goMenu.addItem(item)
        }
        goMenu.addItem(.separator())
        for spec in SectionMenuSpec.secondary {
            let item = makeItem(
                spec.section.title,
                action: #selector(AppDelegate.navigateToSection(_:)),
                key: spec.section.isWorkInProgress ? "" : spec.keyEquivalent,
                modifiers: shiftCommand,
                target: target
            )
            item.tag = spec.section.rawValue
            if spec.section.isWorkInProgress {
                item.isEnabled = false
                item.toolTip = "WIP"
            }
            goMenu.addItem(item)
        }
        goMenuItem.submenu = goMenu
        mainMenu.addItem(goMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(makeItem("Minimize", action: #selector(NSWindow.performMiniaturize(_:)), key: "m"))
        windowMenu.addItem(makeItem("Zoom", action: #selector(NSWindow.performZoom(_:))))
        windowMenu.addItem(.separator())
        windowMenu.addItem(makeItem("Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:))))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        // Help menu
        let helpMenuItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(makeItem("\(appName) Help", action: #selector(AppDelegate.showQuickStart(_:)), target: target))
        helpMenu.addItem(makeItem("Privacy & Data", action: #selector(AppDelegate.showPrivacy(_:)), target: target))
        helpMenu.addItem(.separator())
        helpMenu.addItem(makeItem("Reveal README", action: #selector(AppDelegate.revealReadme(_:)), target: target))
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)

        return MainMenuBuildResult(
            mainMenu: mainMenu,
            windowMenu: windowMenu,
            servicesMenu: servicesMenu,
            helpMenu: helpMenu,
            resetMenuItem: resetItem,
            recentMenu: recentMenu
        )
    }
}
