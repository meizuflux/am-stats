import AppKit
import SwiftUI

// MARK: - Sections

enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general
    case motion
    case data
    case diagnostics
    case privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .motion: return "Motion"
        case .data: return "Data"
        case .diagnostics: return "Diagnostics"
        case .privacy: return "Privacy"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .motion: return "figure.walk.motion"
        case .data: return "folder"
        case .diagnostics: return "stethoscope"
        case .privacy: return "lock.shield"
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
}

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
            case .motion:
                MotionSettingsSection(settings: settings)
            case .data:
                DataSettingsSection(store: store, actions: actions)
            case .diagnostics:
                DiagnosticsSettingsSection(store: store, actions: actions)
            case .privacy:
                PrivacySettingsSection(settings: settings)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(white: 0.105))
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
            Picker(
                "Default time range",
                selection: Binding(
                    get: { settings.defaultRange },
                    set: { settings.defaultRange = $0 }
                )
            ) {
                ForEach(TimeRange.allCases, id: \.self) { range in
                    Text(rangeTitle(range)).tag(range)
                }
            }
            .accessibilityLabel("Default time range for new windows")
            .accessibilityHint("The overview opens with this range each time the app launches.")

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
            Button("Reset All Settings to Defaults…", role: .destructive) {
                showResetConfirmation = true
            }
            .accessibilityLabel("Reset all settings to defaults")
        } header: {
            Text("Reset")
        } footer: {
            Text("Restores the default time range (30 Days), Follow System motion, and an expanded sidebar.")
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
private struct MotionSettingsSection: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Section {
            Picker(
                "Reduce motion",
                selection: Binding(
                    get: { settings.reduceMotionPolicy },
                    set: { settings.reduceMotionPolicy = $0 }
                )
            ) {
                ForEach(ReduceMotionPolicy.allCases, id: \.self) { policy in
                    Text(policy.title).tag(policy)
                }
            }
            .pickerStyle(.radioGroup)
            .accessibilityLabel("Reduce motion")
            .accessibilityHint("Controls animations across charts, navigation, and transitions.")

            Text(settings.reduceMotionPolicy.detail)
                .font(.callout)
                .foregroundStyle(.secondary)

            LabeledContent("Effective now") {
                Text(settings.shouldReduceMotion() ? "Reduced" : "Full motion")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Accessibility")
        } footer: {
            Text("Follow System honors System Settings › Accessibility › Display › Reduce motion. Changes apply immediately.")
                .foregroundStyle(.secondary)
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

        Section {
            if let current = actions.current {
                Text(current.date.formatted(date: .long, time: .standard)).fontWeight(.semibold)
                Text("\(current.active ? "Current import" : "Open saved import") · \(ByteCountFormatter.string(fromByteCount: current.bytes, countStyle: .file))")
                    .foregroundStyle(.secondary)
            } else {
                Text(actions.status).foregroundStyle(.secondary)
            }
            HStack {
                Button("Reimport…") { actions.reimport() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("Choose the same export or a different folder to build a fresh import.")
                Spacer()
                if let current = actions.current {
                    Button("Reveal") { actions.reveal(current) }
                    Divider().padding(.horizontal, 6)
                }
                Button("Move to Trash…", role: .destructive) {
                    if let current = actions.current { actions.remove(current) }
                }.disabled(actions.current?.removable != true)
            }
        } header: {
            Text("Open dashboard")
        } footer: {
            Text(actions.current?.removable == false
                 ? "An unsafe legacy dashboard prevents removal. You can still reimport."
                 : "Reimport creates a fresh snapshot. Your original export stays untouched.")
        }

        Section {
            ForEach(actions.items.filter { $0.id != actions.current?.id }) { item in
                let title = item.date.formatted(date: .abbreviated, time: .standard)
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).fontWeight(.medium)
                        Text("\(item.active ? "Active" : "Saved") · \(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)) · \(item.id.uuidString.prefix(8))")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    Button("Reveal") { actions.reveal(item) }
                        .accessibilityLabel("Reveal snapshot from \(title)")
                    Divider().padding(.horizontal, 6)
                    Button("Move to Trash…", role: .destructive) { actions.remove(item) }
                        .disabled(!item.removable)
                        .accessibilityLabel("Move snapshot from \(title) to Trash")
                }.padding(.vertical, 4)
            }
        } header: {
            if actions.items.count > (actions.current == nil ? 0 : 1) { Text("Other managed imports") }
        }

        Section {
            SettingsPathRow(
                title: "Snapshot file",
                value: snapshotPath ?? "No snapshot path was supplied."
            )
            HStack(spacing: 10) {
                Button("Reveal in Finder") { actions.revealSnapshot() }
                    .disabled(!snapshotExists)
                    .accessibilityLabel("Reveal snapshot in Finder")
                Button("Copy Path") { actions.copySnapshotPath() }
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
                        .foregroundStyle(status.isAvailable ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                    Text(status.fileName)
                        .font(.system(.body, design: .monospaced))
                    Spacer(minLength: 12)
                    Text(status.isAvailable ? "Available" : "Not found")
                        .foregroundStyle(.secondary)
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
        } footer: {
            Text("Counts, dates, and durations only. No artist names, titles, identifiers, or paths are included.")
                .foregroundStyle(.secondary)
        }

        Section {
            Button("Copy Diagnostics") {
                actions.copyDiagnostics()
                didCopy = true
            }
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

@MainActor
private struct PrivacySettingsSection: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Listening analysis stays local")
                        .font(.body.weight(.medium))
                    Text("Listening history is read and analyzed offline on this Mac. Imports, tests, headless checks, and captures never access the network.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "lock.shield")
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("On-device only")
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
            LabeledContent("External metadata") {
                Text("Off (CLI opt-in only)")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("External metadata: off, command line opt-in only")
        } header: {
            Text("External metadata") }
        footer: {
            Text("External metadata commands remain opt-in through the command line only (for example, just itunes-fetch). The app never invokes them automatically.")
                .foregroundStyle(.secondary)
        }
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
            status = "No managed folder is configured. Only verified app imports can move to Trash."
            hostingView.rootView = makeRootView()
            return
        }
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { try? controls.list() }.value
            guard let self, revision == token else { return }
            items = result ?? []
            status = current == nil
                ? "This dashboard is a legacy file, an external snapshot, or could not be verified. Only verified app imports can move to Trash."
                : ""
            hostingView.rootView = makeRootView()
        }
    }

    private func confirm(_ item: SnapshotDataControls.Item) {
        guard let window, let controls, canModify() else { return unavailable() }
        let alert = NSAlert()
        alert.messageText = "Move snapshot from \(item.date.formatted(date: .abbreviated, time: .standard)) to Trash?"
        let effect = current == item ? "This dashboard will close and Welcome will open." :
            item.active ? "The default import will be removed. This dashboard will stay open." :
            "This saved snapshot will be removed. This dashboard will stay open."
        alert.informativeText = "\(item.id.uuidString)\n\(effect) Your original export and other snapshots will stay untouched."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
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

    private func unavailable(_ message: String = "Data changed, is busy, or cannot be moved safely. Reopen Settings to refresh.") {
        items = []
        status = message
        hostingView.rootView = makeRootView()
    }
    private let shellView = NSView()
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
        window.backgroundColor = Theme.canvas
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
        shellView.wantsLayer = true
        shellView.translatesAutoresizingMaskIntoConstraints = true
        shellView.setLayerBackground(Theme.canvas)
        shellView.frame = NSRect(x: 0, y: 0, width: 640, height: 500)
        shellView.autoresizingMask = [.width, .height]

        contentContainer.wantsLayer = true
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.setLayerBackground(Theme.canvas)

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
                remove: { [weak self] in self?.confirm($0) }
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
