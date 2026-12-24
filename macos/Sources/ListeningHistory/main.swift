import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: DashboardWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var store: DashboardStore?
    private let snapshotPath: String?
    private let showSettingsOnLaunch: Bool
    private let appearanceOverride: AppearanceMode?

    init(snapshotPath: String?, showSettingsOnLaunch: Bool = false, appearanceOverride: AppearanceMode? = nil) {
        self.snapshotPath = snapshotPath
        self.showSettingsOnLaunch = showSettingsOnLaunch
        self.appearanceOverride = appearanceOverride
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = AppSettings.shared
        AppearanceSupport.apply(appearanceOverride ?? settings.appearance, to: NSApp)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appSettingsDidChange(_:)),
            name: .appSettingsDidChange,
            object: nil
        )

        let store = DashboardStore.load(path: snapshotPath ?? "")
        if store.loadError == nil {
            store.setRange(settings.defaultRange)
        }
        self.store = store
        let controller = DashboardWindowController(store: store)
        self.windowController = controller

        buildMainMenu(controller: controller)
        controller.showWindow(nil)
        if store.loadError == nil && settings.startWithSidebarCollapsed {
            controller.navigation.setSidebarCollapsed(true, animated: false)
        }
        NSApp.activate(ignoringOtherApps: true)
        if showSettingsOnLaunch {
            showSettings(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc private func appSettingsDidChange(_ notification: Notification) {
        guard appearanceOverride == nil,
              let changed = notification.object as? AppSettings, changed === AppSettings.shared else { return }
        AppearanceSupport.apply(changed.appearance, to: NSApp)
    }

    private func buildMainMenu(controller: DashboardWindowController) {
        let appName = "Listening History"
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Time Range menu (window also handles Cmd+1/2/3/4 directly)
        let rangeMenuItem = NSMenuItem()
        let rangeMenu = NSMenu(title: "Time Range")

        let item7 = NSMenuItem(title: "Last 7 Days", action: #selector(select7Days), keyEquivalent: "1")
        item7.target = self
        let item30 = NSMenuItem(title: "Last 30 Days", action: #selector(select30Days), keyEquivalent: "2")
        item30.target = self
        let item90 = NSMenuItem(title: "Last 90 Days", action: #selector(select90Days), keyEquivalent: "3")
        item90.target = self
        let itemAll = NSMenuItem(title: "All Time", action: #selector(selectAllTime), keyEquivalent: "4")
        itemAll.target = self
        let resetItem = NSMenuItem(title: "Reset View", action: #selector(resetView), keyEquivalent: "0")
        resetItem.target = self
        resetItem.isEnabled = false
        controller.resetMenuItem = resetItem

        rangeMenu.addItem(item7)
        rangeMenu.addItem(item30)
        rangeMenu.addItem(item90)
        rangeMenu.addItem(itemAll)
        rangeMenu.addItem(.separator())
        rangeMenu.addItem(resetItem)
        rangeMenuItem.submenu = rangeMenu
        mainMenu.addItem(rangeMenuItem)

        // View menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let sidebarItem = NSMenuItem(title: "Toggle Sidebar", action: #selector(toggleSidebar), keyEquivalent: "\\")
        sidebarItem.target = self
        viewMenu.addItem(sidebarItem)
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func showSettings(_ sender: Any?) {
        guard let store = store else { return }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(store: store, settings: .shared)
        }
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func select7Days() { windowController?.setRange(.days7) }
    @objc private func select30Days() { windowController?.setRange(.days30) }
    @objc private func select90Days() { windowController?.setRange(.days90) }
    @objc private func selectAllTime() { windowController?.setRange(.allTime) }
    @objc private func resetView() { windowController?.resetView() }
    @objc private func toggleSidebar() { windowController?.toggleSidebar() }
}

// MARK: - CLI Flags & absolute snapshot path

struct LaunchOptions {
    let snapshotPath: String?
    let verify: Bool
    let captureDir: String?
    let showSettings: Bool
    let appearance: AppearanceMode?

    init(args: [String]) {
        var snapshotPath: String?
        var verify = false
        var captureDir: String?
        var showSettings = false
        var appearance: AppearanceMode?
        var i = 1
        func followingValue(after flag: String) -> String? {
            guard i + 1 < args.count else { return nil }
            let candidate = args[i + 1]
            guard candidate != "--", !candidate.hasPrefix("--") else { return nil }
            i += 1
            return candidate
        }
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--snapshot=") {
                let value = String(arg.dropFirst("--snapshot=".count))
                if !value.isEmpty { snapshotPath = value }
            } else if arg.hasPrefix("--capture-dir=") {
                let value = String(arg.dropFirst("--capture-dir=".count))
                if !value.isEmpty { captureDir = value }
            } else if arg.hasPrefix("--appearance=") {
                let value = String(arg.dropFirst("--appearance=".count)).lowercased()
                if let mode = AppearanceMode(rawValue: value) { appearance = mode }
            } else {
                switch arg {
                case "--verify":
                    verify = true
                case "--snapshot":
                    if let value = followingValue(after: "--snapshot") {
                        snapshotPath = value
                    }
                case "--capture-dir":
                    if let value = followingValue(after: "--capture-dir") {
                        captureDir = value
                    }
                case "--show-settings":
                    showSettings = true
                case "--appearance":
                    if let value = followingValue(after: "--appearance"),
                       let mode = AppearanceMode(rawValue: value.lowercased()) {
                        appearance = mode
                    }
                default:
                    if !arg.hasPrefix("--"), snapshotPath == nil {
                        snapshotPath = arg
                    }
                }
            }
            i += 1
        }
        self.snapshotPath = snapshotPath
        self.verify = verify
        self.captureDir = captureDir
        self.showSettings = showSettings
        self.appearance = appearance
    }
}

let options = LaunchOptions(args: CommandLine.arguments)

if options.verify {
    let store = DashboardStore.load(path: options.snapshotPath ?? "")
    if let err = store.loadError {
        fputs("ERROR: \(err)\n", stderr)
        exit(1)
    }
    let engine = MetalChartEngine.shared
    let t7 = store.computeTotalMilliseconds(for: .days7)
    let t30 = store.computeTotalMilliseconds(for: .days30)
    let t90 = store.computeTotalMilliseconds(for: .days90)
    let tAll = store.computeTotalMilliseconds(for: .allTime)
    let snapshot = store.snapshot
    let thirtyDaySnapshot = snapshot
    store.setRange(.allTime)
    let allTimeSnapshot = store.snapshot
    let ok = (engine != nil)
    // Deliberately report only counts, durations, and capability flags — never
    // artist/genre names or other snapshot contents.
    let payload: [String: Any] = [
        "ok": ok,
        "schemaVersion": 1,
        "rows": store.entries.count,
        "endDate": snapshot.endDateISO,
        "totalsMilliseconds": [
            "days7": NSNumber(value: t7),
            "days30": NSNumber(value: t30),
            "days90": NSNumber(value: t90),
            "allTime": NSNumber(value: tAll)
        ],
        "totalsMinutes": [
            "days7": store.computeTotalMinutes(for: .days7),
            "days30": store.computeTotalMinutes(for: .days30),
            "days90": store.computeTotalMinutes(for: .days90),
            "allTime": store.computeTotalMinutes(for: .allTime)
        ],
        "allTimeDays": allTimeSnapshot.dayCount,
        "allTimeActiveDays": allTimeSnapshot.activeDaysCount,
        "allTimeChartBuckets": allTimeSnapshot.chartBuckets.count,
        "allTimeChartGranularity": allTimeSnapshot.chartGranularity.rawValue,
        "uniqueArtists30d": thirtyDaySnapshot.windowUniqueArtistsCount,
        "rankedArtistRows30d": thirtyDaySnapshot.totalRankedArtistCount,
        "visibleArtistRows30d": thirtyDaySnapshot.visibleArtists.count,
        "unassignedArtistMilliseconds30d": NSNumber(value: thirtyDaySnapshot.unassignedArtist?.milliseconds ?? 0),
        "unassignedArtistMinutes30d": thirtyDaySnapshot.unassignedArtist?.minutes ?? 0,
        "hasUnassignedArtist30d": thirtyDaySnapshot.unassignedArtist != nil,
        "genreBuckets30d": thirtyDaySnapshot.totalGenreCount,
        "visibleGenreRows30d": thirtyDaySnapshot.genreBreakdown.count,
        "hasOtherBucket30d": thirtyDaySnapshot.genreBreakdown.contains(where: \.isOther),
        "metalDevice": engine?.device.name ?? "UNAVAILABLE",
        "shaderSource": engine?.librarySourceKind ?? "UNAVAILABLE"
    ]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    }
    exit(ok ? 0 : 1)
}

if let captureDir = options.captureDir {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    AppearanceSupport.apply(options.appearance ?? .light, to: app)
    let store = DashboardStore.load(path: options.snapshotPath ?? "")
    if let err = store.loadError {
        fputs("ERROR: \(err)\n", stderr)
        exit(1)
    }
    let controller = DashboardWindowController(store: store)
    do {
        try SnapshotCapture.capture(controller: controller, outputDir: captureDir)
        exit(0)
    } catch {
        fputs("ERROR: \(error)\n", stderr)
        exit(1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate(
    snapshotPath: options.snapshotPath,
    showSettingsOnLaunch: options.showSettings,
    appearanceOverride: options.appearance
)
app.delegate = delegate
app.run()
