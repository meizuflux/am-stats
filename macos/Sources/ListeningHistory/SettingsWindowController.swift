import AppKit
import SwiftUI

// MARK: - Sections

enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general
    case motion
    case data
    case diagnostics
    case appearance
    case privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .motion: return "Motion"
        case .data: return "Data"
        case .diagnostics: return "Diagnostics"
        case .appearance: return "Appearance"
        case .privacy: return "Privacy"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .motion: return "figure.walk.motion"
        case .data: return "folder"
        case .diagnostics: return "stethoscope"
        case .appearance: return "circle.lefthalf.filled"
        case .privacy: return "lock.shield"
        }
    }
}

struct SettingsActions {
    var revealSnapshot: @MainActor () -> Void
    var copySnapshotPath: @MainActor () -> Void
    var copyDiagnostics: @MainActor () -> Void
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
            case .appearance:
                AppearanceSettingsSection(settings: settings)
            case .motion:
                MotionSettingsSection(settings: settings)
            case .data:
                DataSettingsSection(store: store, actions: actions)
            case .diagnostics:
                DiagnosticsSettingsSection(store: store, actions: actions)
            case .privacy:
                PrivacySettingsSection()
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 500)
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
            Text("Restores the default time range (30 Days), System appearance, Follow System motion, and an expanded sidebar.")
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
        }
    }
}

@MainActor
private struct AppearanceSettingsSection: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Section {
            Picker(
                "Appearance",
                selection: Binding(
                    get: { settings.appearance },
                    set: { settings.appearance = $0 }
                )
            ) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            .accessibilityLabel("Application appearance")
            .accessibilityHint("Choose System, Light, or Dark. Changes apply immediately to all windows.")

            HStack(spacing: 8) {
                Image(systemName: settings.appearance.symbolName)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(settings.appearance.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("Theme")
        } footer: {
            Text("System follows the appearance setting in System Settings › Appearance. Light and Dark override it for every window, menu, and chart.")
                .foregroundStyle(.secondary)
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
            .accessibilityHint("Controls animations across charts, navigation, and Replay.")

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
            Text("Only the aggregate dashboard.json is loaded by this window.")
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
            Text("Presence only. Settings never reads or displays the contents of these files.")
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
    var body: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("All data stays local")
                        .font(.body.weight(.medium))
                    Text("Listening history is read from files on this Mac. The app is offline and never makes network requests.")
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
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    let settings: AppSettings
    let store: DashboardStore

    private var hostingView: NSHostingView<SettingsRootView>!
    private(set) var selectedSection: SettingsSection = .general

    private static let toolbarIdentifier = NSToolbar.Identifier("ListeningHistory.SettingsToolbar")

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
        window.contentMinSize = NSSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        window.center()

        super.init(window: window)

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = Self.itemIdentifier(for: .general)
        window.toolbar = toolbar

        hostingView = NSHostingView(rootView: makeRootView())
        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = NSRect(origin: .zero, size: NSSize(width: 640, height: 500))
        window.contentView = hostingView
        window.setContentSize(NSSize(width: 640, height: 500))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeRootView() -> SettingsRootView {
        SettingsRootView(
            settings: settings,
            section: selectedSection,
            store: store,
            actions: SettingsActions(
                revealSnapshot: { [weak self] in self?.revealSnapshotInFinder() },
                copySnapshotPath: { [weak self] in self?.copySnapshotPath() },
                copyDiagnostics: { [weak self] in self?.copyDiagnostics() }
            )
        )
    }

    // MARK: Sections

    func selectSection(_ section: SettingsSection) {
        selectedSection = section
        window?.toolbar?.selectedItemIdentifier = Self.itemIdentifier(for: section)
        hostingView?.rootView = makeRootView()
    }

    private static func itemIdentifier(for section: SettingsSection) -> NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("ListeningHistory.Settings.\(section.rawValue)")
    }

    private func section(for identifier: NSToolbarItem.Identifier) -> SettingsSection? {
        SettingsSection.allCases.first { Self.itemIdentifier(for: $0) == identifier }
    }

    @objc private func selectSectionFromToolbar(_ sender: NSToolbarItem) {
        guard let section = section(for: sender.itemIdentifier) else { return }
        selectSection(section)
    }

    // MARK: NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsSection.allCases.map(Self.itemIdentifier(for:))
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsSection.allCases.map(Self.itemIdentifier(for:))
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsSection.allCases.map(Self.itemIdentifier(for:))
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let section = section(for: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = section.title
        item.paletteLabel = section.title
        item.toolTip = "\(section.title) settings"
        item.image = NSImage(systemSymbolName: section.systemImage, accessibilityDescription: section.title)
        item.target = self
        item.action = #selector(selectSectionFromToolbar(_:))
        item.isBordered = true
        return item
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
