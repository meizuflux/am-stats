import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private let recentStore = RecentSourcesStore()
    private var windowController: DashboardWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var onboardingWindow: NSWindow?
    private var welcomeView: WelcomeView?
    private var importView: ImportView?
    private weak var resetMenuItem: NSMenuItem?
    private let recentMenu = NSMenu(title: "Open Recent")
    private var recentMenuSources: [RecentSource] = []
    private var repoRoot: URL?
    private var currentDataDir: URL?
    private var currentImportRunner: (any ImportProcessRunning)?
    private var currentImportJob: ImportJob?

    private struct ImportJob {
        let input: URL
        let dataDir: URL
        let skipDiscovery: Bool
    }

    init(options: LaunchOptions) {
        self.options = options
        super.init()
    }

    private var cwd: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath) }
    private var executablePath: String? { Bundle.main.executableURL?.path }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = AppSettings.shared
        AppearanceSupport.apply(options.appearance ?? settings.appearance, to: NSApp)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appSettingsDidChange(_:)),
            name: .appSettingsDidChange,
            object: nil
        )
        repoRoot = RepoRootResolver.resolve(
            environment: ProcessInfo.processInfo.environment,
            cwd: cwd,
            executablePath: executablePath
        )
        buildMainMenu()
        refreshRecentMenu()
        launchInitialFlow()
        if options.showSettings, windowController != nil {
            showSettings(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc private func appSettingsDidChange(_ notification: Notification) {
        guard options.appearance == nil,
              let changed = notification.object as? AppSettings, changed === AppSettings.shared else { return }
        AppearanceSupport.apply(changed.appearance, to: NSApp)
    }

    // MARK: - Launch routing

    private func launchInitialFlow() {
        let fm = FileManager.default

        // Explicit snapshot without import inputs: open it directly, otherwise show Welcome.
        if let rawSnapshot = options.snapshotPath, options.inputPath == nil, !options.generate, !options.importOnly {
            let url = SnapshotPreparer.resolveSnapshotPath(rawSnapshot, repoRoot: repoRoot, cwd: cwd)
            if SnapshotValidator.isValid(url) {
                currentDataDir = url.deletingLastPathComponent()
                openDashboard(snapshotURL: url)
            } else {
                let defaultDashboard = (try? SnapshotPreparer.resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd))?
                    .appendingPathComponent("dashboard.json")
                let isMissingImplicitDefault = defaultDashboard?.path == url.path && !fm.fileExists(atPath: url.path)
                if isMissingImplicitDefault {
                    // A bare `run.command` launch with no generated snapshot should
                    // land on the calm Welcome screen, not an error wall.
                    showWelcome(error: nil)
                } else {
                    let detail = SnapshotValidator.errorMessage(for: url) ?? "The dashboard snapshot could not be loaded."
                    showWelcome(error: "Could not open that dashboard snapshot.\n\(detail)")
                }
            }
            return
        }

        // Input folder / generate: fast-path an existing valid dashboard unless --generate.
        if options.inputPath != nil || options.generate || options.importOnly {
            guard let repoRoot else {
                showWelcome(error: ImportFailure.invalidConfiguration("Could not locate the am-stats repository. Set AM_STATS_ROOT or run from inside the repository.").message)
                return
            }
            let dataDir: URL
            do {
                dataDir = try SnapshotPreparer.resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd)
            } catch {
                showWelcome(error: error.localizedDescription)
                return
            }
            currentDataDir = dataDir
            let target = dataDir.appendingPathComponent("dashboard.json")
            let inputRaw = options.inputPath ?? "temp"
            let inputURL = SnapshotPreparer.resolveInputPath(inputRaw, repoRoot: repoRoot, cwd: cwd)

            if !options.generate, !options.importOnly, SnapshotValidator.isValid(target) {
                openDashboard(snapshotURL: target)
                return
            }
            if options.noGenerate {
                let detail = SnapshotValidator.errorMessage(for: target) ?? "No valid dashboard.json exists in \(dataDir.path)."
                showWelcome(error: "Could not open the existing dashboard.\n\(detail)")
                return
            }
            if !fm.fileExists(atPath: inputURL.path) {
                showWelcome(error: "The export folder could not be found at \(inputURL.path). Choose an Apple Music export folder to continue.")
                return
            }
            guard ExportFolderInspector.looksLikeAppleMusicExport(inputURL) else {
                showWelcome(error: ImportFailure.invalidExport(inputURL.path).message)
                return
            }
            startImport(input: inputURL, dataDir: dataDir, reuseExisting: false)
            return
        }

        // Default launch: use analysis/local/dashboard.json when valid, else Welcome.
        let dataDir = try? SnapshotPreparer.resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd)
        currentDataDir = dataDir
        if let dataDir {
            let target = dataDir.appendingPathComponent("dashboard.json")
            if SnapshotValidator.isValid(target) {
                openDashboard(snapshotURL: target)
                return
            }
            if options.noGenerate {
                let detail = SnapshotValidator.errorMessage(for: target) ?? "No valid dashboard.json exists in \(dataDir.path)."
                showWelcome(error: "Could not open the existing dashboard.\n\(detail)")
                return
            }
        }
        showWelcome(error: nil)
    }

    // MARK: - Dashboard window

    private func openDashboard(snapshotURL: URL) {
        let store = DashboardStore.load(path: snapshotURL.path)
        if let error = store.loadError {
            showWelcome(error: "Could not open that dashboard snapshot.\n\(error)")
            return
        }
        let settings = AppSettings.shared
        store.setRange(settings.defaultRange)
        currentImportRunner?.cancel()
        currentImportRunner = nil
        currentImportJob = nil
        currentDataDir = snapshotURL.deletingLastPathComponent()

        onboardingWindow?.orderOut(nil)
        onboardingWindow?.close()
        onboardingWindow = nil
        welcomeView = nil
        importView = nil

        windowController?.close()
        let controller = DashboardWindowController(store: store)
        controller.resetMenuItem = resetMenuItem
        windowController = controller
        controller.showWindow(nil)
        if settings.startWithSidebarCollapsed {
            controller.navigation.setSidebarCollapsed(true, animated: false)
        }
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshRecentMenu()
    }

    private func openDashboardIfPossible() {
        guard let dataDir = currentImportJob?.dataDir ?? currentDataDir else { return }
        let target = dataDir.appendingPathComponent("dashboard.json")
        guard SnapshotValidator.isValid(target) else {
            showWelcome(error: "No valid dashboard snapshot exists in \(dataDir.path) yet.")
            return
        }
        openDashboard(snapshotURL: target)
    }

    // MARK: - Onboarding window

    private func showOnboarding(view: NSView, title: String) {
        let window: NSWindow
        if let existing = onboardingWindow {
            window = existing
            window.title = title
            window.contentView = view
        } else {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = title
            window.backgroundColor = Theme.canvas
            window.minSize = NSSize(width: 860, height: 640)
            window.isReleasedWhenClosed = false
            window.center()
            window.contentView = view
            onboardingWindow = window
        }
        view.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 980, height: 720)
        view.autoresizingMask = [.width, .height]
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showWelcome(error: String?) {
        currentImportRunner?.cancel()
        currentImportRunner = nil
        currentImportJob = nil
        importView = nil

        let view = WelcomeView()
        view.onImportFolder = { [weak self] in self?.chooseExportFolder() }
        view.onOpenSnapshot = { [weak self] in self?.chooseSnapshot() }
        view.onUseExistingLocal = { [weak self] in self?.openExistingLocalDashboard() }
        view.onOpenRecent = { [weak self] source in self?.openRecentSource(source) }
        view.onDropExportFolder = { [weak self] url in self?.handleImportFolder(url) }
        view.onDropSnapshot = { [weak self] url in self?.openSnapshotFromUser(url) }
        view.setUseExistingLocalAvailable(existingLocalDashboardExists())
        view.setRecentSources(recentStore.load())
        if let error, !error.isEmpty {
            view.setState(.error(error))
        }
        welcomeView = view
        showOnboarding(view: view, title: "Listening History")
    }

    private func existingLocalDashboardURL() -> URL? {
        repoRoot?.appendingPathComponent("analysis/local/dashboard.json")
    }

    private func existingLocalDashboardExists() -> Bool {
        guard let url = existingLocalDashboardURL() else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func openExistingLocalDashboard() {
        guard let url = existingLocalDashboardURL() else {
            showWelcome(error: "Could not locate the repository's analysis/local folder.")
            return
        }
        openSnapshotFromUser(url)
    }

    // MARK: - Import flow

    private func handleImportFolder(_ url: URL) {
        guard ExportFolderInspector.looksLikeAppleMusicExport(url) else {
            showWelcome(error: ImportFailure.invalidExport(url.path).message)
            return
        }
        guard let repoRoot else {
            showWelcome(error: ImportFailure.invalidConfiguration("Could not locate the am-stats repository. Set AM_STATS_ROOT or run from inside the repository.").message)
            return
        }
        let dataDir: URL
        do {
            dataDir = try SnapshotPreparer.resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd)
        } catch {
            showWelcome(error: error.localizedDescription)
            return
        }
        startImport(input: url, dataDir: dataDir, reuseExisting: false)
    }

    private func startImport(input: URL, dataDir: URL, reuseExisting: Bool) {
        if reuseExisting {
            let target = dataDir.appendingPathComponent("dashboard.json")
            if SnapshotValidator.isValid(target) {
                currentDataDir = dataDir
                openDashboard(snapshotURL: target)
                return
            }
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: input.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            showWelcome(error: ImportFailure.missingExport(input.path).message)
            return
        }
        guard ExportFolderInspector.looksLikeAppleMusicExport(input) else {
            showWelcome(error: ImportFailure.invalidExport(input.path).message)
            return
        }
        let service: ImportService
        do {
            service = try ImportService.resolve(
                repoRoot: repoRoot,
                environment: ProcessInfo.processInfo.environment,
                cwd: cwd,
                executablePath: executablePath
            )
        } catch let failure as ImportFailure {
            showWelcome(error: failure.message)
            return
        } catch {
            showWelcome(error: error.localizedDescription)
            return
        }

        let plan = service.commands(input: input, dataDir: dataDir, skipDiscovery: options.skipDiscovery)
        let view = ImportView(frame: .zero)
        view.configure(
            steps: plan.map { ImportView.Step(id: $0.id, title: $0.title, isOptional: $0.isOptional) },
            inputPath: input.path,
            dataDir: dataDir.path
        )
        view.onCancel = { [weak self] in self?.cancelCurrentImport() }
        view.onRetry = { [weak self] in self?.retryCurrentImport() }
        view.onOpenFolder = { [weak self] in self?.revealDataFolder(nil) }
        view.onOpenDashboard = { [weak self] in self?.openDashboardIfPossible() }
        importView = view
        welcomeView = nil
        showOnboarding(view: view, title: "Import Listening History")

        let runner = ProcessImportRunner()
        currentImportRunner = runner
        let job = ImportJob(input: input, dataDir: dataDir, skipDiscovery: options.skipDiscovery)
        currentImportJob = job
        currentDataDir = dataDir
        view.apply(.running(stepIndex: 0, total: plan.count, stepTitle: plan.first?.title ?? "Preparing"))

        let onProgress: @Sendable (ImportProgress) -> Void = { [weak self] progress in
            DispatchQueue.main.async {
                self?.importView?.setStep(progress)
            }
        }
        let onOutput: @Sendable (String) -> Void = { [weak self] line in
            DispatchQueue.main.async {
                self?.importView?.appendLog(line)
            }
        }
        let skipDiscovery = options.skipDiscovery
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<URL, ImportFailure>
            do {
                let dashboard = try service.runPipeline(
                    input: input,
                    dataDir: dataDir,
                    skipDiscovery: skipDiscovery,
                    runner: runner,
                    onProgress: onProgress,
                    onOutput: onOutput
                )
                result = .success(dashboard)
            } catch let failure as ImportFailure {
                result = .failure(failure)
            } catch {
                result = .failure(.validationFailed(error.localizedDescription))
            }
            DispatchQueue.main.async {
                self?.finishImport(result, input: input, dataDir: dataDir)
            }
        }
    }

    private func cancelCurrentImport() {
        currentImportRunner?.cancel()
        importView?.statusLabel.stringValue = "Cancelling…"
        importView?.cancelButton.isEnabled = false
    }

    private func retryCurrentImport() {
        guard let job = currentImportJob else { return }
        startImport(input: job.input, dataDir: job.dataDir, reuseExisting: false)
    }

    private func finishImport(_ result: Result<URL, ImportFailure>, input: URL, dataDir: URL) {
        currentImportRunner = nil
        switch result {
        case .success(let dashboardURL):
            recentStore.add(path: input.path, kind: .exportFolder, dataDir: dataDir.path)
            refreshRecentMenu()
            currentDataDir = dataDir
            importView?.apply(.succeeded(dataDir: dataDir.path))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.importView != nil, self.onboardingWindow != nil else { return }
                self.openDashboard(snapshotURL: dashboardURL)
            }
        case .failure(let failure):
            if failure == .cancelled {
                importView?.apply(.cancelled)
            } else {
                importView?.apply(.failed(message: failure.message, details: failure.details))
            }
        }
    }

    // MARK: - Panels and recent sources

    private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.title = "Import Apple Music Export Folder"
        panel.message = "Choose the extracted Apple Music export folder containing Apple Music Activity."
        panel.prompt = "Import"
        if panel.runModal() == .OK, let url = panel.url {
            handleImportFolder(url)
        }
    }

    private func chooseSnapshot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.title = "Open Dashboard Snapshot"
        panel.message = "Choose a dashboard.json snapshot."
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url {
            openSnapshotFromUser(url)
        }
    }

    private func openSnapshotFromUser(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard SnapshotValidator.isValid(standardized) else {
            let detail = SnapshotValidator.errorMessage(for: standardized) ?? "The file is not a valid dashboard snapshot."
            showWelcome(error: "That file isn't a valid dashboard snapshot.\n\(detail)")
            return
        }
        recentStore.add(path: standardized.path, kind: .snapshot, dataDir: nil)
        refreshRecentMenu()
        openDashboard(snapshotURL: standardized)
    }

    private func openRecentSource(_ source: RecentSource) {
        let url = source.url
        guard FileManager.default.fileExists(atPath: url.path) else {
            refreshRecentMenu()
            welcomeView?.setRecentSources(recentStore.load())
            let message = "That recent source is no longer available at \(url.path)."
            if welcomeView != nil { welcomeView?.setState(.error(message)) } else { showWelcome(error: message) }
            return
        }
        switch source.kind {
        case .snapshot:
            openSnapshotFromUser(url)
        case .exportFolder:
            let dataDir: URL?
            if let raw = source.dataDir {
                dataDir = URL(fileURLWithPath: raw)
            } else if let repoRoot {
                dataDir = try? SnapshotPreparer.resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd)
            } else {
                dataDir = nil
            }
            guard let dataDir else {
                showWelcome(error: ImportFailure.invalidConfiguration("Could not resolve the data directory for that recent export.").message)
                return
            }
            if SnapshotValidator.isValid(dataDir.appendingPathComponent("dashboard.json")) {
                currentDataDir = dataDir
                openDashboard(snapshotURL: dataDir.appendingPathComponent("dashboard.json"))
            } else {
                startImport(input: url, dataDir: dataDir, reuseExisting: false)
            }
        }
    }

    private func refreshRecentMenu() {
        recentMenuSources = recentStore.load()
        recentMenu.removeAllItems()
        if recentMenuSources.isEmpty {
            let empty = NSMenuItem(title: "No Recent Sources", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
        } else {
            for (index, source) in recentMenuSources.enumerated() {
                let item = NSMenuItem(title: source.displayName, action: #selector(openRecentMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.toolTip = source.path
                recentMenu.addItem(item)
            }
        }
        recentMenu.addItem(.separator())
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecentSources(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !recentMenuSources.isEmpty
        recentMenu.addItem(clear)
    }

    @objc private func openRecentMenuItem(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < recentMenuSources.count else { return }
        openRecentSource(recentMenuSources[sender.tag])
    }

    @objc private func clearRecentSources(_ sender: Any?) {
        recentStore.clear()
        refreshRecentMenu()
        welcomeView?.setRecentSources([])
    }

    @objc private func importExportFolder(_ sender: Any?) { chooseExportFolder() }
    @objc private func openSnapshot(_ sender: Any?) { chooseSnapshot() }

    @objc private func revealDataFolder(_ sender: Any?) {
        let fm = FileManager.default
        let candidate = currentDataDir
            ?? (try? SnapshotPreparer.resolveDataDirectory(options.dataDir, repoRoot: repoRoot, cwd: cwd))
            ?? repoRoot?.appendingPathComponent("analysis/local")
        guard let candidate else { return }
        if fm.fileExists(atPath: candidate.path) {
            NSWorkspace.shared.open(candidate)
        } else if fm.fileExists(atPath: candidate.deletingLastPathComponent().path) {
            NSWorkspace.shared.open(candidate.deletingLastPathComponent())
        } else if let repoRoot {
            NSWorkspace.shared.open(repoRoot)
        }
    }

    // MARK: - Main menu

    private func buildMainMenu() {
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

        // File menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let importItem = NSMenuItem(title: "Import Export Folder…", action: #selector(importExportFolder(_:)), keyEquivalent: "i")
        importItem.target = self
        fileMenu.addItem(importItem)
        let openSnapshotItem = NSMenuItem(title: "Open Snapshot…", action: #selector(openSnapshot(_:)), keyEquivalent: "o")
        openSnapshotItem.target = self
        fileMenu.addItem(openSnapshotItem)
        fileMenu.addItem(.separator())
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = recentMenu
        fileMenu.addItem(recentItem)
        fileMenu.addItem(.separator())
        let revealItem = NSMenuItem(title: "Reveal Data Folder", action: #selector(revealDataFolder(_:)), keyEquivalent: "")
        revealItem.target = self
        fileMenu.addItem(revealItem)
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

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
        resetMenuItem = resetItem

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
        guard let store = windowController?.store else { return }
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

// MARK: - Headless CLI helpers

private func writeStderrLine(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

private func writeStdoutLine(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

private func runImportPipelineHeadless(options: LaunchOptions, force: Bool, toStdout: Bool) throws -> URL {
    let progress: @Sendable (ImportProgress) -> Void = { progress in
        let message = "Step \(progress.stepNumber)/\(progress.total): \(progress.stepTitle)"
        if toStdout { writeStdoutLine(message) } else { writeStderrLine(message) }
    }
    let output: @Sendable (String) -> Void = { line in
        if toStdout { writeStdoutLine(line) } else { writeStderrLine(line) }
    }
    return try SnapshotPreparer.resolveSnapshotPath(
        options: options,
        forcePipeline: force,
        onProgress: progress,
        onOutput: output
    )
}

let options = LaunchOptions(args: CommandLine.arguments)

if let parseError = options.parseError {
    fputs("ERROR: \(parseError)\n\(LaunchOptions.usage)\n", stderr)
    exit(2)
}

if options.verify {
    let snapshotURL: URL
    do {
        snapshotURL = try runImportPipelineHeadless(options: options, force: false, toStdout: false)
    } catch {
        let message = (error as? ImportFailure)?.message ?? error.localizedDescription
        fputs("ERROR: \(message)\n", stderr)
        exit(1)
    }
    let store = DashboardStore.load(path: snapshotURL.path)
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
    let snapshotURL: URL
    do {
        snapshotURL = try runImportPipelineHeadless(options: options, force: false, toStdout: false)
    } catch {
        let message = (error as? ImportFailure)?.message ?? error.localizedDescription
        fputs("ERROR: \(message)\n", stderr)
        exit(1)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    AppearanceSupport.apply(options.appearance ?? .light, to: app)
    let store = DashboardStore.load(path: snapshotURL.path)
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

if options.importOnly {
    do {
        let dashboard = try runImportPipelineHeadless(options: options, force: true, toStdout: true)
        writeStdoutLine("Import complete. Dashboard validated at \(dashboard.path)")
        exit(0)
    } catch {
        let message = (error as? ImportFailure)?.message ?? error.localizedDescription
        if let failure = error as? ImportFailure, !failure.details.isEmpty {
            fputs("ERROR: \(message)\n\(failure.details)\n", stderr)
        } else {
            fputs("ERROR: \(message)\n", stderr)
        }
        exit(1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate(options: options)
app.delegate = delegate
app.run()
