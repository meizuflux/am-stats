import AppKit
import SwiftUI


@MainActor
struct DiagnosticsSettingsSection: View {
    let store: DashboardStore
    let actions: SettingsActions
    @State private var didCopy = false

    var body: some View {
        let summary = SettingsDiagnostics.summary(store: store)

        SettingsGlassCard("Summary") {
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "App version",
                    value: "\(SettingsDiagnostics.appVersion) (\(SettingsDiagnostics.buildNumber))"
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Snapshot schema",
                    value: "\(SettingsDiagnostics.supportedSchemaVersion)"
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Aggregate rows",
                    value: "\(store.entries.count)"
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Date span",
                    value: dateSpanText
                )
            }
            SettingsCardDivider()
            SettingsCardRow {
                SettingsKeyValueRow(
                    label: "Total duration",
                    value: FormatSupport.formatDuration(minutes: store.computeTotalMinutes(for: .allTime))
                )
            }
        }

        SettingsGlassCard("Export") {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        actions.copyDiagnostics()
                        didCopy = true
                    } label: {
                        Label("Copy Diagnostics", systemImage: "doc.on.doc")
                    }
                    .settingsGlassButton(.neutral, compact: true)
                    .accessibilityLabel("Copy aggregate diagnostics to clipboard")

                    if didCopy {
                        Text("Copied aggregate summary to the clipboard.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Diagnostics copied to clipboard")
                    }

                    Text(summary)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var dateSpanText: String {
        guard store.loadError == nil, store.entries.count > 0 else { return "Unavailable" }
        let start = CivilDate.fromDayNumber(store.allTimeStartDayNumber).isoString
        let end = CivilDate.fromDayNumber(store.endDayNumber).isoString
        return "\(start) to \(end) (\(store.allTimeDayCount) days)"
    }
}
