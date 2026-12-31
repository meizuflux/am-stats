import AppKit
import SwiftUI


@MainActor
struct GeneralSettingsSection: View {
    @ObservedObject var settings: AppSettings
    var subscriptionScope: SubscriptionScopeInfo?
    @State private var showResetConfirmation = false

    var body: some View {
        SettingsGlassCard("History range") {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        Text(Self.subscriptionToggleTitle)
                            .font(.system(size: 13))
                            .foregroundStyle(Color(nsColor: Theme.textPrimary))
                        Spacer(minLength: 12)
                        Toggle(
                            Self.subscriptionToggleTitle,
                            isOn: Binding(
                                get: { settings.startAtSubscription },
                                set: { settings.startAtSubscription = $0 }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Color(nsColor: Theme.raspberry))
                        .disabled(!Self.isToggleAvailable(subscriptionScope))
                        .accessibilityLabel(Self.subscriptionToggleTitle)
                        .accessibilityHint("Applies immediately. Earlier listening is hidden, not deleted.")
                    }
                    Text(Self.subscriptionDetail(scope: subscriptionScope, enabled: settings.startAtSubscription))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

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
            footer: "Restores the default time range (30 Days), subscription start, Follow System motion, artwork lookup, an expanded sidebar, and hidden work-in-progress sections."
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

    static let subscriptionToggleTitle = "Start at my first Apple Music subscription"

    static func isToggleAvailable(_ scope: SubscriptionScopeInfo?) -> Bool {
        scope?.hidesListening == true
    }

    /// Plain-language explanation naming the start date and the amount hidden.
    static func subscriptionDetail(scope: SubscriptionScopeInfo?, enabled: Bool) -> String {
        guard let scope else {
            return "Unavailable: this import has no Apple Music subscription history, so all listening is shown."
        }
        guard scope.hidesListening else {
            return "Nothing to hide: no listening was recorded before your subscription began (\(scope.firstDay))."
        }
        let hidden = FormatSupport.formatDuration(milliseconds: scope.hiddenMilliseconds)
        let days = scope.hiddenDayCount == 1 ? "1 day" : "\(scope.hiddenDayCount) days"
        if enabled {
            return "Listening before \(scope.firstDay) is hidden everywhere, not deleted (\(hidden) across \(days)). Turn this off to show your full history."
        }
        return "Showing your full history. Turning this on starts every view at \(scope.firstDay) and hides \(hidden) of earlier listening across \(days); nothing is deleted."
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
