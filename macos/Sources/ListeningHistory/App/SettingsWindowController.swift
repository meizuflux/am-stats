import AppKit
import SwiftUI

// MARK: - Sections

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
}

// MARK: - Liquid Glass SwiftUI helpers

private struct SettingsGlassMenuPicker<Selection: Hashable>: View {
    let title: String
    let options: [Selection]
    let selection: Binding<Selection>
    let label: (Selection) -> String
    var accessibilityHint: String?

    var body: some View {
        LabeledContent(title) {
            Menu {
                ForEach(options, id: \.self) { option in
                    Button {
                        selection.wrappedValue = option
                    } label: {
                        if option == selection.wrappedValue {
                            Label(label(option), systemImage: "checkmark")
                        } else {
                            Text(label(option))
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(label(selection.wrappedValue))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(nsColor: Theme.textSecondary))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .amGlassSurface(
                    cornerRadius: 10,
                    tint: Color(nsColor: Theme.controlGlassTint),
                    interactive: true,
                    fallbackMaterial: .regularMaterial,
                    fallbackFill: Color(nsColor: Theme.controlSurface),
                    fallbackBorder: Color.white.opacity(0.14),
                    fallbackBorderWidth: 0.75
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(label(selection.wrappedValue))
            .accessibilityHint(accessibilityHint ?? "")
        }
    }
}

private struct SettingsStatusBadge: View {
    let text: String
    var tint: Color = Color(nsColor: Theme.textSecondary)
    var background: Color = Color.white.opacity(0.08)

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(background, in: Capsule())
    }
}

// MARK: - Window backdrop

// MARK: - SwiftUI content

@MainActor
struct SettingsRootView: View {
    @ObservedObject var settings: AppSettings
    let section: SettingsSection
    let store: DashboardStore
    let actions: SettingsActions

    var body: some View {
        Form {
            switch section {
            case .general:
                GeneralSettingsSection(settings: settings)
            case .data:
                DataSettingsSection(store: store, actions: actions)
            case .diagnostics:
                DiagnosticsSettingsSection(store: store, actions: actions)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .tint(Color(nsColor: .systemRed))
        .frame(minWidth: 560, idealWidth: 640, minHeight: 280, idealHeight: 444)
        .accessibilityElement(children: .contain)
    }
}

@MainActor
private struct GeneralSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @State private var showResetConfirmation = false

    var body: some View {
        Section {
            SettingsGlassMenuPicker(
                title: "Default time range",
                options: TimeRange.allCases,
                selection: Binding(
                    get: { settings.defaultRange },
                    set: { settings.defaultRange = $0 }
                ),
                label: rangeTitle,
                accessibilityHint: "The overview opens with this range each time the app launches."
            )

            Text("Applied when a window opens and whenever you change it while viewing the overview or years sections.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Toggle(
                "Start with sidebar collapsed",
                isOn: Binding(
                    get: { settings.startWithSidebarCollapsed },
                    set: { settings.startWithSidebarCollapsed = $0 }
                )
            )
            .accessibilityLabel("Start with sidebar collapsed")
            .accessibilityHint("Applies the next time the app launches.")
        } header: {
            Text("Startup")
        } footer: {
            Text("Preferences are stored locally in your user defaults.")
                .foregroundStyle(.secondary)
        }

        Section {
            SettingsGlassMenuPicker(
                title: "Reduce motion",
                options: ReduceMotionPolicy.allCases,
                selection: Binding(
                    get: { settings.reduceMotionPolicy },
                    set: { settings.reduceMotionPolicy = $0 }
                ),
                label: \.title,
                accessibilityHint: "Controls animations across charts, navigation, and transitions."
            )

            Text(settings.reduceMotionPolicy.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
        } header: {
            Text("Accessibility")
        }

        Section {
            Toggle(
                ArtworkPrivacyCopy.toggleTitle,
                isOn: Binding(
                    get: { settings.fetchMissingArtworkFromApple },
                    set: { settings.fetchMissingArtworkFromApple = $0 }
                )
            )
            .accessibilityLabel(ArtworkPrivacyCopy.toggleTitle)
            .accessibilityHint(ArtworkPrivacyCopy.disclosure)

            Text(ArtworkPrivacyCopy.disclosure)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Artwork lookup")
        }

        Section {
            Button("Reset All Settings to Defaults…", role: .destructive) {
                showResetConfirmation = true
            }
            .amGlassButtonStyle(.destructive, compact: true)
            .accessibilityLabel("Reset all settings to defaults")
        } header: {
            Text("Reset")
        } footer: {
            Text("Restores the default time range (30 Days), Follow System motion, artwork lookup, and an expanded sidebar.")
                .foregroundStyle(.secondary)
        }
        .alert("Reset all settings to defaults?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive) {
                settings.resetToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your snapshot data is not affected.")
        }
    }

    private func rangeTitle(_ range: TimeRange) -> String {
        switch range {
        case .days7: return "Last 7 Days"
        case .days30: return "Last 30 Days"
        case .days90: return "Last 90 Days"
        case .allTime: return "All Time"
        case .custom: return "Custom"
        }
    }
}

@MainActor
private struct DataSettingsSection: View {
    let store: DashboardStore
    let actions: SettingsActions

    var body: some View {
        let snapshotPath = store.sourcePath
        let directoryPath = SettingsDataInspector.dataDirectoryURL(for: snapshotPath)?.path
        let snapshotExists = SettingsDataInspector.snapshotExists(for: snapshotPath)
        let statuses = SettingsDataInspector.siblingStatuses(for: snapshotPath)
        let otherItems = actions.items.filter { $0.id != actions.current?.id }
        let removableItems = actions.items.filter(\.removable)
        let totalBytes = actions.items.reduce(Int64(0)) { $0 + $1.bytes }

        Section {
            if let current = actions.current {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(current.date.formatted(date: .long, time: .standard))
                            .font(.body.weight(.semibold))
                        SettingsStatusBadge(
                            text: current.active ? "Current" : "Open saved",
                            tint: current.active ? Color(nsColor: Theme.raspberryDeep) : Color(nsColor: Theme.textSecondary),
                            background: current.active ? Color(nsColor: Theme.raspberryTint) : Color.white.opacity(0.08)
                        )
                    }
                    Text(ByteCountFormatter.string(fromByteCount: current.bytes, countStyle: .file))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(actions.status)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button {
                    actions.reimport()
                } label: {
                    Label("Reimport…", systemImage: "arrow.triangle.2.circlepath")
                }
                .amGlassButtonStyle(.prominent)
                .accessibilityHint("Choose the same export or a different folder to build a fresh import.")

                Spacer(minLength: 8)

                if let current = actions.current {
                    Button {
                        actions.reveal(current)
                    } label: {
                        Label("Show in Folder", systemImage: "folder")
                    }
                    .amGlassButtonStyle(.neutral)
                }

                Button(role: .destructive) {
                    if let current = actions.current { actions.remove(current) }
                } label: {
                    Label("Delete…", systemImage: "trash")
                }
                .amGlassButtonStyle(.destructive)
                .disabled(actions.current?.removable != true)
            }
            .padding(.top, 2)
        } header: {
            Text("Open dashboard")
        } footer: {
            Text(actions.current?.removable == false
                 ? "An unsafe legacy dashboard prevents deletion. You can still reimport."
                 : "Reimport creates a fresh snapshot. Your original export stays untouched.")
        }

        if !actions.items.isEmpty {
            Section {
                ForEach(otherItems) { item in
                    let title = item.date.formatted(date: .abbreviated, time: .standard)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(title)
                                    .font(.body.weight(.medium))
                                if item.active {
                                    SettingsStatusBadge(
                                        text: "Active",
                                        tint: Color(nsColor: Theme.raspberryDeep),
                                        background: Color(nsColor: Theme.raspberryTint)
                                    )
                                }
                            }
                            Text("\(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)) · \(item.id.uuidString.prefix(8))")
                                .foregroundStyle(.secondary)
                                .font(.callout.monospacedDigit())
                        }
                        Spacer(minLength: 8)
                        Button {
                            actions.reveal(item)
                        } label: {
                            Label("Show in Folder", systemImage: "folder")
                        }
                        .amGlassButtonStyle(.neutral, compact: true)
                        .accessibilityLabel("Show snapshot from \(title) in folder")

                        Button(role: .destructive) {
                            actions.remove(item)
                        } label: {
                            Text("Delete…")
                        }
                        .amGlassButtonStyle(.destructive, compact: true)
                        .disabled(!item.removable)
                        .accessibilityLabel("Delete snapshot from \(title)")
                    }
                    .padding(.vertical, 3)
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(actions.items.count) managed \(actions.items.count == 1 ? "snapshot" : "snapshots")")
                            .font(.callout.weight(.medium))
                        Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) + " total")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button(role: .destructive) {
                        actions.removeAll()
                    } label: {
                        Label("Delete All…", systemImage: "trash")
                    }
                    .amGlassButtonStyle(.destructive, compact: true)
                    .disabled(removableItems.isEmpty)
                    .accessibilityLabel("Delete all snapshots")
                }
                .padding(.vertical, 2)
            } header: {
                Text(otherItems.isEmpty ? "Manage snapshots" : "Other managed imports")
            }
        }

        Section {
            SettingsPathRow(
                title: "Snapshot file",
                value: snapshotPath ?? "No snapshot path was supplied."
            )
            HStack(spacing: 8) {
                Button {
                    actions.revealSnapshot()
                } label: {
                    Label("Show in Folder", systemImage: "folder")
                }
                .amGlassButtonStyle(.neutral, compact: true)
                .disabled(!snapshotExists)
                .accessibilityLabel("Show snapshot in folder")

                Button {
                    actions.copySnapshotPath()
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                }
                .amGlassButtonStyle(.neutral, compact: true)
                .disabled(snapshotPath == nil)
                .accessibilityLabel("Copy snapshot path")
            }

            SettingsPathRow(
                title: "Data directory",
                value: directoryPath ?? "Unavailable"
            )
        } header: {
            Text("Snapshot")
        } footer: {
            Text(SettingsWindowController.snapshotFooterText)
                .foregroundStyle(.secondary)
        }

        Section {
            ForEach(statuses) { status in
                HStack(spacing: 8) {
                    Image(systemName: status.isAvailable ? "checkmark.circle.fill" : "minus.circle")
                        .foregroundStyle(status.isAvailable ? Color(nsColor: Theme.successText) : Color.secondary)
                        .accessibilityHidden(true)
                    Text(status.fileName)
                        .font(.system(.body, design: .monospaced))
                    Spacer(minLength: 12)
                    SettingsStatusBadge(
                        text: status.isAvailable ? "Available" : "Not found",
                        tint: status.isAvailable ? Color(nsColor: Theme.successText) : Color(nsColor: Theme.textTertiary),
                        background: status.isAvailable ? Color(nsColor: Theme.successFill) : Color.white.opacity(0.05)
                    )
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(status.fileName), \(status.isAvailable ? "available" : "not found")")
            }
        } header: {
            Text("Optional sibling files")
        } footer: {
            Text("Availability only. Report contents are never displayed here.")
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct DiagnosticsSettingsSection: View {
    let store: DashboardStore
    let actions: SettingsActions
    @State private var didCopy = false

    var body: some View {
        let summary = SettingsDiagnostics.summary(store: store)

        Section {
            LabeledContent("App version") {
                Text("\(SettingsDiagnostics.appVersion) (\(SettingsDiagnostics.buildNumber))")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Snapshot schema") {
                Text("\(SettingsDiagnostics.supportedSchemaVersion)")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Aggregate rows") {
                Text("\(store.entries.count)")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Date span") {
                Text(dateSpanText)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Total duration") {
                Text(FormatSupport.formatDuration(minutes: store.computeTotalMinutes(for: .allTime)))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Summary")
        }

        Section {
            Button {
                actions.copyDiagnostics()
                didCopy = true
            } label: {
                Label("Copy Diagnostics", systemImage: "doc.on.doc")
            }
            .amGlassButtonStyle(.neutral, compact: true)
            .accessibilityLabel("Copy aggregate diagnostics to clipboard")
            if didCopy {
                Text("Copied aggregate summary to the clipboard.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Diagnostics copied to clipboard")
            }
            Text(summary)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Export")
        }
    }

    private var dateSpanText: String {
        guard store.loadError == nil, store.entries.count > 0 else { return "Unavailable" }
        let start = CivilDate.fromDayNumber(store.allTimeStartDayNumber).isoString
        let end = CivilDate.fromDayNumber(store.endDayNumber).isoString
        return "\(start) to \(end) (\(store.allTimeDayCount) days)"
    }
}

private struct SettingsPathRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.body.weight(.medium))
            Text(value)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }
}

// MARK: - Window controller

@MainActor
final class SettingsWindowController: NSWindowController {
    static let snapshotFooterText = "Loads the DuckDB snapshot and verified aggregate sibling files from this directory."

    let settings: AppSettings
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
                ? "This dashboard is a legacy file, an external snapshot, or could not be verified. Only verified app imports can be deleted."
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
    private let shellView = TranslucentBackdropView(
        material: .underWindowBackground,
        fallbackColor: Theme.canvas,
        tintColor: Theme.settingsShellTint
    )
    let tabBar = SettingsTabBarView()
    private let contentContainer = NSView()
    private(set) var selectedSection: SettingsSection = .general

    init(store: DashboardStore, settings: AppSettings = .shared) {
        self.store = store
        self.settings = settings

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.backgroundColor = .clear
        window.isOpaque = false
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
        window.setContentSize(NSSize(width: 640, height: 500))

        tabBar.onSelect = { [weak self] section in
            self?.selectSection(section)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildShell() {
        shellView.translatesAutoresizingMaskIntoConstraints = true
        shellView.frame = NSRect(x: 0, y: 0, width: 640, height: 500)
        shellView.autoresizingMask = [.width, .height]

        contentContainer.wantsLayer = true
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor

        shellView.addSubview(tabBar)
        shellView.addSubview(contentContainer)
        NSLayoutConstraint.activate([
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
                removeAll: { [weak self] in self?.confirmDeleteAll() }
            )
        )
    }

    // MARK: Sections

    func selectSection(_ section: SettingsSection) {
        selectedSection = section
        tabBar.setSelectedSection(section)
        hostingView?.rootView = makeRootView()
    }

    // MARK: Actions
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
