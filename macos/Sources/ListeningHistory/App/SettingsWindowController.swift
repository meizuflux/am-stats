import AppKit
import SwiftUI


enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general
    case data
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .data: return "Data"
        case .diagnostics: return "Diagnostics"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .data: return "folder"
        case .diagnostics: return "stethoscope"
        }
    }
}

struct SettingsActions {
    var revealSnapshot: @MainActor () -> Void
    var copySnapshotPath: @MainActor () -> Void
    var copyDiagnostics: @MainActor () -> Void
    var items: [SnapshotDataControls.Item] = []
    var status = ""
    var current: SnapshotDataControls.Item?
    var reimport: @MainActor () -> Void = {}
    var reveal: @MainActor (SnapshotDataControls.Item) -> Void = { _ in }
    var remove: @MainActor (SnapshotDataControls.Item) -> Void = { _ in }
    var removeAll: @MainActor () -> Void = {}
    var inspectArtworkCache: @MainActor () -> Void = {}
    var prefetchTopCovers: @MainActor () -> Void = {}
}


@MainActor
struct SettingsRootView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var artworkCache: ArtworkCacheInspectorModel
    let section: SettingsSection
    let store: DashboardStore
    let actions: SettingsActions

    var body: some View {
        ScrollView {
            SettingsGlassContainer(spacing: 18) {
                switch section {
                case .general:
                    GeneralSettingsSection(settings: settings)
                case .data:
                    DataSettingsSection(
                        settings: settings,
                        artworkCache: artworkCache,
                        store: store,
                        actions: actions
                    )
                case .diagnostics:
                    DiagnosticsSettingsSection(store: store, actions: actions)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 22)
            .background(AlwaysVisibleScrollerConfigurator())
        }
        .scrollIndicators(.visible)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 280, idealHeight: 590)
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $artworkCache.isInspectorPresented) {
            ArtworkCacheInspectorSheet(model: artworkCache)
        }
    }
}

@MainActor
final class SettingsWindowController: NSWindowController {
    static let snapshotFooterText = "Loads listening.duckdb and verified optional sibling files from this directory."

    let settings: AppSettings
    private(set) var artworkCacheModel: ArtworkCacheInspectorModel
    private(set) var store: DashboardStore

    private var hostingView: NSHostingView<SettingsRootView>!
    private var controls: SnapshotDataControls?
    private var items: [SnapshotDataControls.Item] = []
    private var status = ""
    private var revision = UUID()
    var canModify: () -> Bool = { false }
    var didRemove: (SnapshotDataControls, SnapshotDataControls.Item) -> Void = { _, _ in }
    var didRemoveAll: (SnapshotDataControls, [SnapshotDataControls.Item]) -> Void = { _, _ in }
    var onReimport: () -> Void = {}
    private var opened: SnapshotDataControls.OpenDashboard?
    private var current: SnapshotDataControls.Item? {
        items.first { opened?.belongs(to: $0) == true }
    }

    func refresh(store: DashboardStore, controls: SnapshotDataControls?, opened: SnapshotDataControls.OpenDashboard?) {
        self.store = store
        self.opened = opened
        self.controls = controls
        reload()
        Task { [weak self] in
            await self?.artworkCacheModel.refresh()
        }
    }

    private func reload() {
        revision = UUID()
        let token = revision
        items = []
        status = "Checking imports…"
        hostingView.rootView = makeRootView()
        guard let controls else {
            status = "No managed folder is configured. Only verified app imports can be deleted."
            hostingView.rootView = makeRootView()
            return
        }
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { try? controls.list() }.value
            guard let self, revision == token else { return }
            items = result ?? []
            status = current == nil
                ? "This database is external or could not be verified. Only verified app imports can be deleted."
                : ""
            hostingView.rootView = makeRootView()
        }
    }

    private func confirm(_ item: SnapshotDataControls.Item) {
        guard let window, let controls, canModify() else { return unavailable() }
        let alert = NSAlert()
        alert.messageText = "Delete snapshot from \(item.date.formatted(date: .abbreviated, time: .standard))?"
        let effect = current == item ? "This dashboard will close and Welcome will open." :
            item.active ? "The default import will be removed. This dashboard will stay open." :
            "This saved snapshot will be removed. This dashboard will stay open."
        alert.informativeText = "\(item.id.uuidString)\n\(effect) Your original export and other snapshots will stay untouched."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            guard canModify(), items.contains(item) else { return unavailable() }
            do {
                try controls.moveToTrash(item)
                reload()
                didRemove(controls, item)
            } catch SnapshotDataControls.Failure.rollback {
                unavailable("Could not restore the active pointer. Reopen a verified import before continuing.")
            } catch { unavailable() }
        }
    }

    private func confirmDeleteAll() {
        let targets = items.filter(\.removable)
        guard !targets.isEmpty, let window, let controls, canModify() else { return unavailable() }
        let alert = NSAlert()
        let count = targets.count
        let includesCurrent = current.map { c in targets.contains(c) } ?? false
        alert.messageText = count == 1 ? "Delete 1 snapshot?" : "Delete all \(count) snapshots?"
        let skipped = items.count - targets.count
        let effect = includesCurrent
            ? "This dashboard will close and Welcome will open."
            : "This dashboard will stay open."
        let skippedNote = skipped > 0 ? " \(skipped) protected legacy \(skipped == 1 ? "snapshot" : "snapshots") will be skipped." : ""
        alert.informativeText = "\(effect) Your original export will stay untouched.\(skippedNote)"
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: count == 1 ? "Delete" : "Delete All").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            guard canModify(), targets.allSatisfy({ self.items.contains($0) }) else { return unavailable() }
            do {
                try controls.moveAllToTrash(targets)
                reload()
                didRemoveAll(controls, targets)
            } catch SnapshotDataControls.Failure.rollback {
                unavailable("Could not restore the active pointer. Reopen a verified import before continuing.")
            } catch { unavailable() }
        }
    }

    private func unavailable(_ message: String = "Data changed, is busy, or cannot be deleted safely. Reopen Settings to refresh.") {
        items = []
        status = message
        hostingView.rootView = makeRootView()
    }
    private let shellView = NSView()
    private let backdropView = SettingsWindowBackdropView()
    let tabBar = SettingsTabBarView()
    let contentContainer = NSView()
    private(set) var selectedSection: SettingsSection = .general

    init(
        store: DashboardStore,
        settings: AppSettings = .shared,
        artworkCache: ArtworkCacheInspector = .shared
    ) {
        self.store = store
        self.settings = settings
        self.artworkCacheModel = ArtworkCacheInspectorModel(inspector: artworkCache)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        DarkAppearance.apply(to: window)
        window.contentMinSize = NSSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        buildShell()
        hostingView = NSHostingView(rootView: makeRootView())
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])
        window.contentView = shellView
        window.setContentSize(NSSize(width: 640, height: 650))

        tabBar.onSelect = { [weak self] section in
            self?.selectSection(section)
        }

        Task { [weak self] in
            await self?.artworkCacheModel.refresh()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildShell() {
        shellView.wantsLayer = true
        shellView.translatesAutoresizingMaskIntoConstraints = true
        shellView.layer?.backgroundColor = NSColor.clear.cgColor
        shellView.frame = NSRect(x: 0, y: 0, width: 640, height: 650)
        shellView.autoresizingMask = [.width, .height]

        contentContainer.wantsLayer = true
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor

        shellView.addSubview(backdropView)
        shellView.addSubview(tabBar)
        shellView.addSubview(contentContainer)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: shellView.topAnchor),
            backdropView.leadingAnchor.constraint(equalTo: shellView.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: shellView.trailingAnchor),
            backdropView.bottomAnchor.constraint(equalTo: shellView.bottomAnchor),

            tabBar.topAnchor.constraint(equalTo: shellView.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: shellView.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: shellView.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: SettingsTabBarView.preferredHeight),

            contentContainer.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: shellView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: shellView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: shellView.bottomAnchor)
        ])
    }

    func makeRootView() -> SettingsRootView {
        SettingsRootView(
            settings: settings,
            artworkCache: artworkCacheModel,
            section: selectedSection,
            store: store,
            actions: SettingsActions(
                revealSnapshot: { [weak self] in self?.revealSnapshotInFinder() },
                copySnapshotPath: { [weak self] in self?.copySnapshotPath() },
                copyDiagnostics: { [weak self] in self?.copyDiagnostics() },
                items: items, status: status, current: current,
                reimport: { [weak self] in self?.onReimport() },
                reveal: { [weak self] item in
                    guard let url = try? self?.controls?.verifiedURL(item) else {
                        self?.unavailable()
                        return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                },
                remove: { [weak self] in self?.confirm($0) },
                removeAll: { [weak self] in self?.confirmDeleteAll() },
                inspectArtworkCache: { [weak self] in self?.showArtworkCacheInspector() },
                prefetchTopCovers: { [weak self] in self?.requestTopCoversPrefetch() }
            )
        )
    }


    func selectSection(_ section: SettingsSection) {
        selectedSection = section
        tabBar.setSelectedSection(section)
        hostingView?.rootView = makeRootView()
        if section == .data {
            Task { [weak self] in
                await self?.artworkCacheModel.refresh()
            }
        }
    }


    func showArtworkCacheInspector() {
        artworkCacheModel.isInspectorPresented = true
        Task { [weak self] in
            await self?.artworkCacheModel.refresh()
        }
    }

    func requestTopCoversPrefetch() {
        let path = store.sourcePath
        Task { [weak self] in
            _ = await self?.artworkCacheModel.prefetchTopCovers(beside: path)
        }
    }

    func revealSnapshotInFinder() {
        guard let snapshotPath = store.sourcePath,
              SettingsDataInspector.snapshotExists(for: snapshotPath) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: snapshotPath)])
    }

    @discardableResult
    func copySnapshotPath() -> String? {
        guard let snapshotPath = store.sourcePath else { return nil }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snapshotPath, forType: .string)
        return snapshotPath
    }

    @discardableResult
    func copyDiagnostics() -> String {
        let summary = SettingsDiagnostics.summary(store: store)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(summary, forType: .string)
        return summary
    }
}
