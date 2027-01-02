import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate {
    private let options: LaunchOptions
    private let recentStore = RecentSourcesStore()
    private var windowController: DashboardWindowController?
    private var openDashboardIdentity: SnapshotDataControls.OpenDashboard?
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
    private var dataControls: SnapshotDataControls? {
        guard let configured = try? resolveAppDataDirectory()
        else { return nil }
        return SnapshotDataControls(configured: configured,
            opened: windowController?.store.sourcePath.map { URL(fileURLWithPath: $0) },
            recent: recentStore.load())
    }
    private var currentImportJob: ImportJob?
    private var pendingDashboardURL: URL?
    private var openDashboardWhenReady = false
    private var pendingInspectionID: UUID?

    private struct ImportJob {
        let inputs: [URL]
        let dataDir: URL
    }

    init(options: LaunchOptions) {
        self.options = options
        super.init()
    }

    private var cwd: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath) }
    private var backgroundLaunch: Bool {
        ProcessInfo.processInfo.environment["AMSTATS_BACKGROUND_LAUNCH"] == "1"
    }
    private var executablePath: String? { Bundle.main.executableURL?.path }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DarkAppearance.apply(to: NSApp)
        repoRoot = RepoRootResolver.resolve(
            environment: ProcessInfo.processInfo.environment,
            cwd: cwd,
            executablePath: executablePath
        )
        buildMainMenu()
        refreshRecentMenu()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(subscriptionScopeSettingChanged(_:)),
            name: .appSettingsDidChange,
            object: nil
        )
        launchInitialFlow()
        if options.showSettings, windowController != nil {
            showSettings(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ArtworkFetchPolicy.setImportInProgress(false)
        currentImportRunner?.cancel()
        currentImportRunner = nil
        windowController?.saveSessionState()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === onboardingWindow else { return }
        ArtworkFetchPolicy.setImportInProgress(false)
        currentImportRunner?.cancel()
        currentImportRunner = nil
        currentImportJob = nil
        pendingDashboardURL = nil
        openDashboardWhenReady = false
        pendingInspectionID = nil
        onboardingWindow = nil
        welcomeView = nil
        importView = nil
    }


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
                    .appendingPathComponent(ListeningDatabaseLocation.fileName)
                let isMissingImplicitDefault = defaultDashboard?.path == url.path && !fm.fileExists(atPath: url.path)
                if isMissingImplicitDefault {
                    // A bare `run.command` launch with no generated snapshot should
                    // land on the calm Welcome screen, not an error wall.
                    showWelcome(error: nil)
                } else {
                    let detail = SnapshotValidator.errorMessage(for: url) ?? "The listening database could not be loaded."
                    showWelcome(error: "Could not open that listening database.\n\(detail)")
                }
            }
            return
        }

        // Input folder / generate: fast-path an existing valid dashboard unless --generate.
        if options.inputPath != nil || options.generate || options.importOnly {
            guard repoRoot != nil || BundledRuntimeResolver.resolve() != nil else {
                showWelcome(error: ImportFailure.invalidConfiguration("Could not locate the am-stats repository. Set AM_STATS_ROOT or run from inside the repository.").message)
                return
            }
            let dataDir: URL
            do {
                dataDir = try resolveAppDataDirectory()
            } catch {
                showWelcome(error: error.localizedDescription)
                return
            }
            currentDataDir = dataDir
            if !options.generate, !options.importOnly, dataControls?.needsWelcome() == true {
                showWelcome(error: nil)
                return
            }
            let inputRaw = options.inputPath ?? "temp"
            let inputURL = SnapshotPreparer.resolveInputPath(inputRaw, repoRoot: repoRoot, cwd: cwd)

            if !options.generate, !options.importOnly,
               let target = try? SnapshotResolver.current(in: dataDir, matching: inputURL),
               SnapshotValidator.isValid(target) {
                openDashboard(snapshotURL: target)
                return
            }
            if options.noGenerate {
                showWelcome(error: "No verified snapshot exists for this export. Import it to continue.")
                return
            }
            if !fm.fileExists(atPath: inputURL.path) {
                showWelcome(error: "The export folder could not be found at \(inputURL.path). Choose an Apple Music export folder to continue.")
                return
            }
            var inputIsDirectory: ObjCBool = false
            _ = fm.fileExists(atPath: inputURL.path, isDirectory: &inputIsDirectory)
            if !inputIsDirectory.boolValue {
                showWelcome(error: nil)
                inspectExportAndStartImport(inputURL, dataDir: dataDir)
                return
            }
            let inspection = ExportFolderInspector.inspect(inputURL)
            guard inspection.isValid else {
                showWelcome(error: inspection.message)
                return
            }
            startImport(input: inputURL, dataDir: dataDir, inspection: inspection)
            return
        }

        if dataControls?.needsWelcome() == true {
            showWelcome(error: nil)
            return
        }
        let dataDir = try? resolveAppDataDirectory()
        currentDataDir = dataDir
        if let dataDir {
            guard let target = try? SnapshotResolver.current(in: dataDir) else {
                showWelcome(error: "The current import is incomplete. Reimport or open a saved listening database.")
                return
            }
            if SnapshotValidator.isValid(target) {
                openDashboard(snapshotURL: target)
                return
            }
            if options.noGenerate {
                let detail = SnapshotValidator.errorMessage(for: target) ?? "No valid listening.duckdb exists in \(dataDir.path)."
                showWelcome(error: "Could not open the existing listening database.\n\(detail)")
                return
            }
        }
        showWelcome(error: nil)
    }


    /// Reopens the current snapshot when the subscription-start preference flips,
    /// so every view, cache and window state is rebuilt at the new scope without a relaunch.
    @objc private func subscriptionScopeSettingChanged(_ notification: Notification) {
        guard let controller = windowController,
              controller.store.loadError == nil,
              let path = controller.store.sourcePath else { return }
        let wanted = SubscriptionScope.isEnabled()
            && controller.store.subscriptionScope?.hidesListening == true
        guard wanted != controller.store.isSubscriptionScoped else { return }
        controller.saveSessionState()
        openDashboard(snapshotURL: URL(fileURLWithPath: path), reloadingForScope: true)
    }

    private func openDashboard(snapshotURL: URL, afterImport: Bool = false, reloadingForScope: Bool = false) {
        let store = DashboardStore.load(path: snapshotURL.path)
        if let error = store.loadError {
            showWelcome(error: "Could not open that listening database.\n\(error)")
            return
        }
        let settings = AppSettings.shared
        if !afterImport && !reloadingForScope { store.setRange(settings.defaultRange) }
        ArtworkFetchPolicy.setImportInProgress(false)
        currentImportRunner?.cancel()
        currentImportRunner = nil
        currentImportJob = nil
        pendingDashboardURL = nil
        currentDataDir = snapshotURL.deletingLastPathComponent()

        let previousWindow = onboardingWindow
        onboardingWindow = nil
        welcomeView = nil
        importView = nil

        windowController?.close()
        let controller = DashboardWindowController(store: store, afterImport: afterImport)
        controller.resetMenuItem = resetMenuItem
        controller.onShowSettings = { [weak self] in
            self?.showSettings(nil)
        }
        windowController = controller
        openDashboardIdentity = SnapshotDataControls.OpenDashboard(snapshotURL)
        settingsWindowController?.refresh(store: store, controls: dataControls, opened: openDashboardIdentity)
        controller.showDashboard(replacing: previousWindow)
        if backgroundLaunch {
            controller.window?.orderFront(nil)
        } else {
            controller.window?.makeKeyAndOrderFront(nil)
        }
        controller.dashboardDidOpen()
        if !backgroundLaunch {
            NSApp.activate(ignoringOtherApps: true)
        }
        refreshRecentMenu()
    }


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
            NativeChrome.configureWindow(window)
            window.minSize = NSSize(width: 860, height: 640)
            window.backgroundColor = Theme.canvas
            DarkAppearance.apply(to: window)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.contentView = view
            onboardingWindow = window
        }
        view.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 980, height: 720)
        view.autoresizingMask = [.width, .height]
        if backgroundLaunch {
            window.orderFront(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func showWelcome(error: String?) {
        ArtworkFetchPolicy.setImportInProgress(false)
        currentImportRunner?.cancel()
        currentImportRunner = nil
        currentImportJob = nil
        pendingDashboardURL = nil
        openDashboardWhenReady = false
        pendingInspectionID = nil
        importView = nil

        let view = WelcomeView()
        view.onImportFolder = { [weak self] in self?.chooseExportFolder() }
        view.onOpenSnapshot = { [weak self] in self?.chooseSnapshot() }
        view.onUseExistingLocal = { [weak self] in self?.openExistingLocalDashboard() }
        view.onOpenRecent = { [weak self] source in self?.openRecentSource(source) }
        view.onDropExportFolder = { [weak self] url in self?.handleImportFolder(url) }
        view.onDropZipArchives = { [weak self] urls in self?.inspectExportAndStartImport(urls) }
        view.onDropSnapshot = { [weak self] url in self?.openSnapshotFromUser(url) }
        view.setFetchArtworkEnabled(AppSettings.shared.fetchMissingArtworkFromApple)
        view.onToggleFetchArtwork = { enabled in AppSettings.shared.fetchMissingArtworkFromApple = enabled }
        view.setUseExistingLocalAvailable(existingLocalDashboardExists())
        view.setRecentSources(recentStore.load())
        if let error, !error.isEmpty {
            view.setState(.error(error))
        }
        welcomeView = view
        showOnboarding(view: view, title: "Listening History")
    }

    private func existingLocalDashboardURL() -> URL? {
        guard let controls = dataControls, !controls.needsWelcome() else { return nil }
        return try? SnapshotResolver.current(in: controls.root)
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


    private func resolveAppDataDirectory() throws -> URL {
        if let raw = options.dataDir, !raw.isEmpty {
            return try SnapshotPreparer.resolveDataDirectory(raw, repoRoot: repoRoot, cwd: cwd)
        }
        if let repoRoot {
            return try SnapshotPreparer.resolveDataDirectory(nil, repoRoot: repoRoot, cwd: cwd)
        }
        if BundledRuntimeResolver.resolve() != nil,
           let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return appSupport.appendingPathComponent("ListeningHistory", isDirectory: true).standardizedFileURL
        }
        return try SnapshotPreparer.resolveDataDirectory(nil, repoRoot: nil, cwd: cwd)
    }

    private func handleImportFolder(_ url: URL) {
        inspectExportAndStartImport(url)
    }

    private func reportImportSetupFailure(_ message: String) {
        if welcomeView != nil {
            welcomeView?.setState(.error(message))
        } else if windowController != nil {
            importSetupFailed(message)
        } else {
            showWelcome(error: message)
        }
    }

    private func inspectExportAndStartImport(_ url: URL, dataDir: URL? = nil, replaceExistingWindows: Bool = false) {
        inspectExportAndStartImport([url], dataDir: dataDir, replaceExistingWindows: replaceExistingWindows)
    }

    private func inspectExportAndStartImport(_ urls: [URL], dataDir: URL? = nil, replaceExistingWindows: Bool = false) {
        let inputs = urls.map(\.standardizedFileURL)
        guard let standardized = inputs.first else { return }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory)
        let isArchive = exists && !isDirectory.boolValue
        if isArchive || inputs.count > 1 {
            let token = UUID()
            pendingInspectionID = token
            if welcomeView != nil {
                welcomeView?.setState(.working("Inspecting export archive…"))
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let selected = ExportFolderInspector.inspectSelection(inputs) else { return }
                DispatchQueue.main.async {
                    guard let self, self.pendingInspectionID == token else { return }
                    self.pendingInspectionID = nil
                    self.completeExportInspection(
                        selected.inspection, input: selected.input, additionalInputs: selected.additionalInputs, dataDir: dataDir,
                        replaceExistingWindows: replaceExistingWindows
                    )
                }
            }
        } else {
            pendingInspectionID = nil
            completeExportInspection(
                ExportFolderInspector.inspect(standardized), input: standardized, dataDir: dataDir,
                replaceExistingWindows: replaceExistingWindows
            )
        }
    }

    private func completeExportInspection(
        _ inspection: ExportFolderInspection, input: URL, additionalInputs: [URL] = [], dataDir: URL?,
        replaceExistingWindows: Bool = false
    ) {
        guard inspection.isValid else {
            reportImportSetupFailure(inspection.message)
            return
        }
        let destination: URL
        if let dataDir {
            destination = dataDir
        } else {
            do {
                destination = try resolveAppDataDirectory()
            } catch {
                reportImportSetupFailure(error.localizedDescription)
                return
            }
        }
        startImport(
            input: input, additionalInputs: additionalInputs, dataDir: destination, inspection: inspection,
            replaceExistingWindows: replaceExistingWindows
        )
    }

    private func closeDashboardAndSettings() {
        openDashboardIdentity = nil
        settingsWindowController?.close()
        settingsWindowController = nil
        windowController?.close()
        windowController = nil
    }

    private func returnToExistingDashboard() {
        ArtworkFetchPolicy.setImportInProgress(false)
        currentImportRunner?.cancel()
        currentImportRunner = nil
        currentImportJob = nil
        pendingDashboardURL = nil
        openDashboardWhenReady = false
        currentDataDir = windowController?.store.sourcePath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        onboardingWindow?.orderOut(nil)
        onboardingWindow?.close()
        onboardingWindow = nil
        importView = nil
        windowController?.window?.makeKeyAndOrderFront(nil)
    }

    private func importSetupFailed(_ message: String) {
        guard let window = windowController?.window else {
            showWelcome(error: message)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Could not start the import. Your dashboard is unchanged."
        alert.informativeText = message
        alert.beginSheetModal(for: settingsWindowController?.window?.isVisible == true
            ? settingsWindowController?.window ?? window : window)
    }

    private func startImport(
        input: URL, additionalInputs: [URL] = [], dataDir: URL, inspection: ExportFolderInspection,
        replaceExistingWindows: Bool = false
    ) {
        guard FileManager.default.fileExists(atPath: input.path) else {
            importSetupFailed(ImportFailure.missingExport(input.path).message)
            return
        }
        guard inspection.isValid else {
            importSetupFailed(inspection.message)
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
            importSetupFailed(failure.message)
            return
        } catch {
            importSetupFailed(error.localizedDescription)
            return
        }

        let plan = service.commands(input: input, additionalInputs: additionalInputs, dataDir: dataDir)
        let view = ImportView(frame: .zero)
        view.configure(
            steps: plan.map { ImportView.Step(id: $0.id, title: $0.title, isOptional: $0.isOptional) },
            inputPath: input.path,
            dataDir: dataDir.path
        )
        view.gatesReadyOnPublication = true
        view.onCancel = { [weak self] in self?.cancelCurrentImport() }
        view.onRetry = { [weak self] in self?.retryCurrentImport() }
        view.onChooseAnotherFolder = { [weak self] in self?.chooseExportFolder() }
        view.onBackToWelcome = { [weak self] in self?.showWelcome(error: nil) }
        view.onReturnToDashboard = { [weak self] in self?.returnToExistingDashboard() }
        view.onOpenDashboard = { [weak self] in
            guard let self else { return }
            if let url = self.pendingDashboardURL {
                self.openDashboard(snapshotURL: url, afterImport: true)
            } else {
                // The pipeline's `.complete` event can show the Ready state before
                // publication finishes. Defer the open until finishImport sets the URL.
                self.openDashboardWhenReady = true
            }
        }
        let waveOrigin = welcomeView?.dropZone.wave.handoff
        importView = view
        welcomeView = nil
        showOnboarding(view: view, title: "Import Listening History")
        if replaceExistingWindows {
            closeDashboardAndSettings()
        }
        view.setHasExistingDashboard(windowController != nil)

        ArtworkFetchPolicy.setImportInProgress(true)
        let runner = ProcessImportRunner()
        currentImportRunner?.cancel()
        currentImportRunner = runner
        let job = ImportJob(inputs: [input] + additionalInputs, dataDir: dataDir)
        currentImportJob = job
        pendingDashboardURL = nil
        openDashboardWhenReady = false
        currentDataDir = dataDir
        view.apply(.running(stepIndex: 0, total: plan.count, stepTitle: plan.first?.title ?? "Preparing"))

        if let waveOrigin {
            view.layoutSubtreeIfNeeded()
            view.heroView.continueWave(from: waveOrigin)
        }

        let onEvent: @Sendable (ImportProgressEvent) -> Void = { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.currentImportRunner === runner else { return }
                self.importView?.apply(event: event)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<URL, ImportFailure>
            do {
                let dashboard = try SnapshotDataControls.importing(dataDir) { destination in
                    try service.runPipeline(
                        input: input, additionalInputs: additionalInputs, dataDir: destination,
                        runner: runner, onProgress: nil, onOutput: { _ in }, onEvent: onEvent
                    )
                }
                result = .success(dashboard)
            } catch let failure as ImportFailure {
                result = .failure(failure)
            } catch {
                result = .failure(.validationFailed(error.localizedDescription))
            }
            DispatchQueue.main.async {
                guard let self, self.currentImportRunner === runner else { return }
                self.finishImport(result, input: input, additionalInputs: additionalInputs, dataDir: dataDir)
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
        inspectExportAndStartImport(job.inputs, dataDir: job.dataDir)
    }

    private func finishImport(
        _ result: Result<URL, ImportFailure>,
        input: URL,
        additionalInputs: [URL] = [],
        dataDir: URL
    ) {
        ArtworkFetchPolicy.setImportInProgress(false)
        currentImportRunner = nil
        switch result {
        case .success(let dashboardURL):
            let published = dashboardURL.deletingLastPathComponent()
            recentStore.add(
                path: input.path,
                kind: .exportFolder,
                dataDir: published.path,
                additionalPaths: additionalInputs.map(\.path)
            )
            refreshRecentMenu()
            currentImportJob = nil
            currentDataDir = published
            pendingDashboardURL = dashboardURL
            importView?.onOpenDashboard = { [weak self] in
                guard let self, let url = self.pendingDashboardURL else { return }
                self.openDashboard(snapshotURL: url, afterImport: true)
            }
            if openDashboardWhenReady {
                openDashboardWhenReady = false
                openDashboard(snapshotURL: dashboardURL, afterImport: true)
                return
            }
            importView?.apply(.succeeded(dataDir: published.path))
            ArtworkPrefetchCoordinator.shared.scheduleTier1(beside: dashboardURL.path)
        case .failure(let failure):
            openDashboardWhenReady = false
            importView?.setHasExistingDashboard(windowController != nil)
            if failure == .cancelled {
                importView?.apply(.cancelled)
            } else {
                importView?.apply(.failed(message: failure.message, details: failure.details))
            }
        }
    }


    private func startReimport(using reimport: SnapshotDataControls) {
        guard currentImportRunner == nil else { return }
        let opened = windowController?.store.sourcePath.map { URL(fileURLWithPath: $0) }
        let fallback = repoRoot.map {
            SnapshotPreparer.resolveInputPath(options.inputPath ?? "temp", repoRoot: $0, cwd: cwd)
        }
        guard let candidates = reimport.reimportCandidateSources(
            opened: opened,
            recent: recentStore.load(),
            fallback: fallback
        ) else {
            chooseExportFolder(reimport: reimport, replaceExistingWindows: true)
            return
        }
        // Inspect archives once off-main, falling back to folder picker if the export changed.
        let token = UUID()
        pendingInspectionID = token
        let destination = reimport.root
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let selected = ExportFolderInspector.inspectSelection(candidates)
            DispatchQueue.main.async {
                guard let self, self.pendingInspectionID == token, self.currentImportRunner == nil else { return }
                self.pendingInspectionID = nil
                if let selected, selected.inspection.isValid {
                    self.completeExportInspection(
                        selected.inspection,
                        input: selected.input,
                        additionalInputs: selected.additionalInputs,
                        dataDir: destination,
                        replaceExistingWindows: true
                    )
                } else {
                    self.chooseExportFolder(reimport: reimport, replaceExistingWindows: true)
                }
            }
        }
    }

    private func chooseExportFolder(reimport: SnapshotDataControls? = nil, replaceExistingWindows: Bool = false) {
        let panel = NSOpenPanel()
        if let reimport {
            let fallback = repoRoot.map {
                SnapshotPreparer.resolveInputPath(options.inputPath ?? "temp", repoRoot: $0, cwd: cwd)
            }
            panel.directoryURL = reimport.suggestedSource(
                opened: windowController?.store.sourcePath.map { URL(fileURLWithPath: $0) },
                recent: recentStore.load(), fallback: fallback)
        }
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .zip]
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.title = "Import Apple Music Export"
        panel.message = "Choose your export folder or select all the ZIPs from one download. The app will find the Apple Music files."
        panel.prompt = reimport == nil ? "Import" : "Reimport"
        guard panel.runModal() == .OK, currentImportRunner == nil else { return }
        inspectExportAndStartImport(panel.urls, dataDir: reimport?.root, replaceExistingWindows: replaceExistingWindows)
    }

    private func chooseSnapshot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "duckdb") ?? .data]
        panel.title = "Open Listening Database"
        panel.message = "Choose a listening.duckdb database."
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url {
            openSnapshotFromUser(url)
        }
    }

    private func openSnapshotFromUser(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard SnapshotValidator.isValid(standardized) else {
            let detail = SnapshotValidator.errorMessage(for: standardized) ?? "The file is not a valid listening database."
            showWelcome(error: "That file isn't a valid listening database.\n\(detail)")
            return
        }
        recentStore.add(path: standardized.path, kind: .snapshot, dataDir: nil)
        refreshRecentMenu()
        openDashboard(snapshotURL: standardized)
    }

    private func openRecentSource(_ source: RecentSource) {
        let urls = source.urls
        let url = source.url
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            refreshRecentMenu()
            welcomeView?.setRecentSources(recentStore.load())
            let missing = urls.first { !FileManager.default.fileExists(atPath: $0.path) } ?? url
            let message = "That recent source is no longer available at \(missing.path)."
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
            } else {
                dataDir = try? resolveAppDataDirectory()
            }
            guard let dataDir else {
                showWelcome(error: ImportFailure.invalidConfiguration("Could not resolve the data directory for that recent export.").message)
                return
            }
            let pinned = SnapshotResolver.isGeneration(dataDir)
            let dashboard = pinned
                ? try? SnapshotResolver.checkedDashboard(in: dataDir, matchingInputs: urls)
                : try? SnapshotResolver.current(in: dataDir, matchingInputs: urls)
            if let dashboard, SnapshotValidator.isValid(dashboard) {
                openDashboard(snapshotURL: dashboard)
            } else {
                let root = pinned ? dataDir.deletingLastPathComponent().deletingLastPathComponent() : dataDir
                inspectExportAndStartImport(urls, dataDir: root)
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

    @objc func openRecentMenuItem(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < recentMenuSources.count else { return }
        openRecentSource(recentMenuSources[sender.tag])
    }

    @objc func clearRecentSources(_ sender: Any?) {
        recentStore.clear()
        refreshRecentMenu()
        welcomeView?.setRecentSources([])
    }

    @objc func importExportFolder(_ sender: Any?) { chooseExportFolder() }
    @objc func openSnapshot(_ sender: Any?) { chooseSnapshot() }

    @objc func revealDataFolder(_ sender: Any?) {
        let fm = FileManager.default
        let candidate = currentDataDir
            ?? (try? resolveAppDataDirectory())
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


    private func buildMainMenu() {
        let built = MainMenuBuilder.build(recentMenu: recentMenu, target: self)
        resetMenuItem = built.resetMenuItem
        NSApp.mainMenu = built.mainMenu
        NSApp.windowsMenu = built.windowMenu
        NSApp.servicesMenu = built.servicesMenu
        NSApp.helpMenu = built.helpMenu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(navigateToSection(_:)) {
            guard let controller = windowController,
                  let section = HistorySection(rawValue: menuItem.tag) else {
                return false
            }
            return controller.canSelectSection(section)
        }
        if menuItem.action == #selector(navigateBack(_:)) {
            return windowController?.canNavigateBack ?? false
        }
        if menuItem.action == #selector(navigateForward(_:)) {
            return windowController?.canNavigateForward ?? false
        }
        if menuItem.action == #selector(resetView) {
            return windowController?.isResetAvailable ?? false
        }
        if menuItem.action == #selector(select7Days) || menuItem.action == #selector(select30Days)
            || menuItem.action == #selector(select90Days) || menuItem.action == #selector(selectAllTime)
            || menuItem.action == #selector(toggleSidebar) {
            return windowController != nil
        }
        return true
    }

    @objc func showAbout(_ sender: Any?) {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? MenuContent.appVersionFallback
        let build = (info?["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? MenuContent.appBuildFallback
        let icon = NSImage(named: "AppIcon") ?? NSApp.applicationIconImage
        NSApp.orderFrontStandardAboutPanel(options: AboutPanelContent.options(version: version, build: build, icon: icon))
    }

    @objc func showQuickStart(_ sender: Any?) {
        presentHelpAlert(title: MenuContent.quickStartTitle, body: MenuContent.quickStartBody)
    }

    @objc func showPrivacy(_ sender: Any?) {
        presentHelpAlert(title: MenuContent.privacyTitle, body: MenuContent.privacyBody)
    }

    private func presentHelpAlert(title: String, body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc func revealReadme(_ sender: Any?) {
        let fm = FileManager.default
        let candidates: [URL] = [
            repoRoot?.appendingPathComponent("macos/README.md"),
            repoRoot?.appendingPathComponent("README.md"),
            Bundle.main.resourceURL?.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("README.md")
        ].compactMap { $0 }
        if let url = candidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.open(url)
        } else {
            presentHelpAlert(title: "README", body: "The README could not be located next to the app bundle. Open macos/README.md in the repository.")
        }
    }

    @objc func navigateToSection(_ sender: NSMenuItem) {
        guard let controller = windowController,
              let section = HistorySection(rawValue: sender.tag),
              controller.canSelectSection(section) else { return }
        controller.selectSection(section)
    }

    @objc func navigateBack(_ sender: Any?) {
        windowController?.navigateBack()
    }

    @objc func navigateForward(_ sender: Any?) {
        windowController?.navigateForward()
    }

    @objc func showSettings(_ sender: Any?) {
        guard let store = windowController?.store else { return }
        if let existing = settingsWindowController, existing.store !== store {
            existing.close()
            settingsWindowController = nil
        }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(store: store, settings: .shared)
        }
        settingsWindowController?.canModify = { [weak self] in
            guard let self else { return false }
            return currentImportRunner == nil && currentImportJob == nil
        }
        settingsWindowController?.onReimport = { [weak self] in
            guard let self, currentImportRunner == nil else { return }
            if let dataControls {
                startReimport(using: dataControls)
            } else {
                chooseExportFolder(replaceExistingWindows: true)
            }
        }
        settingsWindowController?.didRemove = { [weak self] controls, item in
            guard let self else { return }
            refreshRecentMenu()
            guard controls.removed(item, opened: openDashboardIdentity) else { return }
            openDashboardIdentity = nil
            currentDataDir = nil
            showWelcome(error: nil)
            windowController?.close()
            windowController = nil
            settingsWindowController?.close()
            settingsWindowController = nil
            SessionStateStore.shared.clear()
        }
        settingsWindowController?.didRemoveAll = { [weak self] controls, items in
            guard let self else { return }
            refreshRecentMenu()
            var removedOpened = false
            for item in items {
                if controls.removed(item, opened: openDashboardIdentity) {
                    removedOpened = true
                }
            }
            guard removedOpened else { return }
            openDashboardIdentity = nil
            currentDataDir = nil
            showWelcome(error: nil)
            windowController?.close()
            windowController = nil
            settingsWindowController?.close()
            settingsWindowController = nil
            SessionStateStore.shared.clear()
        }
        settingsWindowController?.refresh(store: store, controls: dataControls, opened: openDashboardIdentity)
        if let window = settingsWindowController?.window, window.isMiniaturized {
            window.deminiaturize(nil)
        }
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func select7Days() { windowController?.setRange(.days7) }
    @objc func select30Days() { windowController?.setRange(.days30) }
    @objc func select90Days() { windowController?.setRange(.days90) }
    @objc func selectAllTime() { windowController?.setRange(.allTime) }
    @objc func resetView() { windowController?.resetView() }
    @objc func toggleSidebar() { windowController?.toggleSidebar() }
}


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
    let repository = RepoRootResolver.resolve()
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    return try SnapshotDataControls.headless(
        options: options, force: force, repository: repository, cwd: cwd
    ) { input, root in
        let service = try ImportService.resolve(
            repoRoot: repository, environment: ProcessInfo.processInfo.environment,
            cwd: cwd, executablePath: Bundle.main.executableURL?.path
        )
        return try SnapshotDataControls.importing(root) { destination in
            try service.runPipeline(
                input: input, dataDir: destination,
                runner: ProcessImportRunner(), onProgress: progress, onOutput: output
            )
        }
    }
}

let options = LaunchOptions(args: CommandLine.arguments)

if let parseError = options.parseError {
    fputs("ERROR: \(parseError)\n\(LaunchOptions.usage)\n", stderr)
    exit(2)
}

if options.verify {
    ArtworkFetchPolicy.setProcessDisabled(true)
    DarkAppearance.apply(to: NSApplication.shared)
    let snapshotURL: URL
    do {
        snapshotURL = try runImportPipelineHeadless(options: options, force: false, toStdout: false)
    } catch {
        let message = (error as? ImportFailure)?.message ?? error.localizedDescription
        fputs("ERROR: \(message)\n", stderr)
        exit(1)
    }
    if SnapshotResolver.isGeneration(snapshotURL.deletingLastPathComponent()) {
        do {
            _ = try SnapshotGeneration.checkedDashboard(in: snapshotURL.deletingLastPathComponent(), matching: nil)
        } catch {
            let message = (error as? ImportFailure)?.message ?? error.localizedDescription
            fputs("ERROR: \(message)\n", stderr)
            exit(1)
        }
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
        "schemaVersion": 2,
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
    ArtworkFetchPolicy.setProcessDisabled(true)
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
    DarkAppearance.apply(to: app)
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
    ArtworkFetchPolicy.setProcessDisabled(true)
    do {
        let dashboard = try runImportPipelineHeadless(options: options, force: true, toStdout: true)
        writeStdoutLine("Import complete. Database validated at \(dashboard.path)")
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
DarkAppearance.apply(to: app)
let delegate = AppDelegate(options: options)
app.delegate = delegate
app.run()
