import AppKit
import SwiftUI


@MainActor
struct GeneralSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @State private var showResetConfirmation = false

    var body: some View {
        SettingsGlassCard(
            "Startup",
            footer: "Preferences are stored locally in your user defaults."
        ) {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 6) {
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsCardDivider()

            SettingsCardRow {
                HStack(spacing: 12) {
                    Text("Start with sidebar collapsed")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    Spacer(minLength: 12)
                    Toggle(
                        "Start with sidebar collapsed",
                        isOn: Binding(
                            get: { settings.startWithSidebarCollapsed },
                            set: { settings.startWithSidebarCollapsed = $0 }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Start with sidebar collapsed")
                    .accessibilityHint("Applies the next time the app launches.")
                }
            }

            SettingsCardDivider()

            SettingsCardRow {
                HStack(spacing: 12) {
                    Text("Show work in progress sections")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(nsColor: Theme.textPrimary))
                    Spacer(minLength: 12)
                    Toggle(
                        "Show work in progress sections",
                        isOn: Binding(
                            get: { settings.showWorkInProgressSections },
                            set: { settings.showWorkInProgressSections = $0 }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Show work in progress sections")
                    .accessibilityHint("Shows disabled Timeline, Discovery, Insights, and Replay placeholders in the sidebar.")
                }
            }
        }

        SettingsGlassCard("Accessibility") {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 6) {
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
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        SettingsGlassCard("Artwork lookup") {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        Text(ArtworkPrivacyCopy.toggleTitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        Spacer(minLength: 12)
                        Toggle(
                            ArtworkPrivacyCopy.toggleTitle,
                            isOn: Binding(
                                get: { settings.fetchMissingArtworkFromApple },
                                set: { settings.fetchMissingArtworkFromApple = $0 }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Color(nsColor: Theme.raspberry))
                        .accessibilityLabel(ArtworkPrivacyCopy.toggleTitle)
                        .accessibilityHint(ArtworkPrivacyCopy.disclosure)
                    }

                    Text(ArtworkPrivacyCopy.disclosure)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        SettingsGlassCard(
            "Reset",
            footer: "Restores the default time range (30 Days), Follow System motion, artwork lookup, an expanded sidebar, and hidden work-in-progress sections."
        ) {
            SettingsCardRow {
                Button("Reset All Settings to Defaults…", role: .destructive) {
                    showResetConfirmation = true
                }
                .settingsGlassButton(.destructive, compact: true)
                .accessibilityLabel("Reset all settings to defaults")
            }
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
