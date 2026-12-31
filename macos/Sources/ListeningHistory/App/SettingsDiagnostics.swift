import Foundation


enum SettingsDataInspector {
    static func snapshotURL(for sourcePath: String?) -> URL? {
        guard let sourcePath, !sourcePath.isEmpty else { return nil }
        return URL(fileURLWithPath: sourcePath)
    }

    static func dataDirectoryURL(for sourcePath: String?) -> URL? {
        snapshotURL(for: sourcePath)?.deletingLastPathComponent().standardizedFileURL
    }

    static func snapshotExists(for sourcePath: String?, fileManager: FileManager = .default) -> Bool {
        guard let url = snapshotURL(for: sourcePath) else { return false }
        return fileManager.fileExists(atPath: url.path)
    }
}


enum SettingsDiagnostics {
    static let supportedSchemaVersion = 2

    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
    }

    static var buildNumber: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
    }

    /// Diagnostics keep the full underlying data visible: when the subscription
    /// scope hides earlier listening, report what is hidden and the unscoped total.
    private static func subscriptionLines(store: DashboardStore, shownMilliseconds: Int64) -> [String] {
        guard let scope = store.subscriptionScope else { return [] }
        guard store.isSubscriptionScoped else {
            return ["Subscription Scope: off (first subscription day \(scope.firstDay); \(scope.hiddenMilliseconds) ms earlier listening available)"]
        }
        let unscoped = SafeMath.saturatingAdd(shownMilliseconds, scope.hiddenMilliseconds)
        return [
            "Subscription Scope: on (starts \(scope.firstDay))",
            "Hidden Before Scope: \(scope.hiddenMilliseconds) ms across \(scope.hiddenDayCount) days (\(scope.hiddenEventCount) events)",
            "Total Duration (unscoped): \(unscoped) ms"
        ]
    }

    /// Builds a pasteable summary containing only aggregate counts, dates, and
    /// version information. Never includes artist, track, album, genre, or
    /// path content.
    static func summary(
        store: DashboardStore,
        appVersion: String = SettingsDiagnostics.appVersion,
        build: String = SettingsDiagnostics.buildNumber
    ) -> String {
        let rows = store.entries.count
        let totalMilliseconds = store.computeTotalMilliseconds(for: .allTime)
        let totalMinutes = store.computeTotalMinutes(for: .allTime)
        let dateSpan: String
        if let error = store.loadError, !error.isEmpty {
            dateSpan = "unavailable"
        } else if rows == 0 {
            dateSpan = "none"
        } else {
            let earliest = CivilDate.fromDayNumber(store.allTimeStartDayNumber).isoString
            let latest = CivilDate.fromDayNumber(store.endDayNumber).isoString
            dateSpan = "\(earliest) to \(latest) (\(store.allTimeDayCount) days)"
        }
        let lines = [
            "Listening History Diagnostics",
            "App Version: \(appVersion) (\(build))",
            "Snapshot Schema: \(supportedSchemaVersion)",
            "Snapshot Loaded: \(store.loadError == nil ? "yes" : "no")",
            "Aggregate Rows: \(rows)",
            "Date Span: \(dateSpan)",
            "Total Duration: \(FormatSupport.formatDuration(minutes: totalMinutes)) (\(totalMinutes) min; \(totalMilliseconds) ms)"
        ] + subscriptionLines(store: store, shownMilliseconds: totalMilliseconds)
        return lines.joined(separator: "\n")
    }
}
