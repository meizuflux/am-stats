import Foundation

// MARK: - Snapshot file inspection (presence only, never contents)

struct SiblingFileStatus: Identifiable, Equatable, Sendable {
    let fileName: String
    let isAvailable: Bool

    var id: String { fileName }
}

enum SettingsDataInspector {
    static let siblingFileNames: [String] = [
        "listening.duckdb",
        "days.json",
        "replay.json",
        "insights.json",
        "statistics.json",
        "songs.json",
        "song_behavior.json",
        "eras.json",
        "library_insights.json",
        "discovery.json",
        "topography.json"
    ]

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

    static func siblingStatuses(
        for sourcePath: String?,
        fileManager: FileManager = .default
    ) -> [SiblingFileStatus] {
        guard let directory = dataDirectoryURL(for: sourcePath) else {
            return siblingFileNames.map { SiblingFileStatus(fileName: $0, isAvailable: false) }
        }
        return siblingFileNames.map { name in
            let path = directory.appendingPathComponent(name).path
            return SiblingFileStatus(fileName: name, isAvailable: fileManager.fileExists(atPath: path))
        }
    }
}

// MARK: - Aggregate-only diagnostics

enum SettingsDiagnostics {
    static let supportedSchemaVersion = 1

    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
    }

    static var buildNumber: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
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
        ]
        return lines.joined(separator: "\n")
    }
}
