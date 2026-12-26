import AppKit
import Combine
import Foundation

extension Notification.Name {
    /// Posted on the main queue whenever any persisted app setting changes.
    /// `object` is the `AppSettings` instance that changed.
    static let appSettingsDidChange = Notification.Name("ListeningHistory.appSettingsDidChange")
}

/// User-facing reduce-motion preference. `followSystem` defers to the
/// accessibility display setting; the other two override it explicitly.
enum ReduceMotionPolicy: String, CaseIterable, Sendable {
    case followSystem = "system"
    case alwaysReduce = "always"
    case neverReduce = "never"

    var title: String {
        switch self {
        case .followSystem: return "Follow System"
        case .alwaysReduce: return "Always Reduce"
        case .neverReduce: return "Never Reduce"
        }
    }

    var detail: String {
        switch self {
        case .followSystem: return "Use the Reduce Motion setting in System Settings › Accessibility › Display."
        case .alwaysReduce: return "Remove transitions and animated reveals throughout the app."
        case .neverReduce: return "Keep transitions even when the system Reduce Motion setting is on."
        }
    }

    func shouldReduceMotion(systemSetting: Bool) -> Bool {
        switch self {
        case .followSystem: return systemSetting
        case .alwaysReduce: return true
        case .neverReduce: return false
        }
    }
}

/// Testable, UserDefaults-backed application preferences.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum Key {
        static let prefix = "amstats.settings."
        static let defaultRange = prefix + "defaultRange"
        static let reduceMotionPolicy = prefix + "reduceMotionPolicy"
        static let startWithSidebarCollapsed = prefix + "startWithSidebarCollapsed"
        static let fetchMissingArtworkFromApple = prefix + "fetchMissingArtworkFromApple"
        static let all: [String] = [
            defaultRange,
            reduceMotionPolicy,
            startWithSidebarCollapsed,
            fetchMissingArtworkFromApple
        ]
    }

    static let fallbackDefaultRange: TimeRange = .days30
    static let fallbackReduceMotionPolicy: ReduceMotionPolicy = .followSystem
    static let fallbackStartWithSidebarCollapsed = false
    static let fallbackFetchMissingArtworkFromApple = true

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Default time range applied to new windows at launch and when changed.
    var defaultRange: TimeRange {
        get {
            guard let stored = defaults.object(forKey: Key.defaultRange) as? NSNumber,
                  let range = TimeRange(rawValue: stored.intValue) else {
                return Self.fallbackDefaultRange
            }
            return range
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.defaultRange)
            didChange()
        }
    }

    var reduceMotionPolicy: ReduceMotionPolicy {
        get {
            guard let raw = defaults.object(forKey: Key.reduceMotionPolicy) as? String,
                  let policy = ReduceMotionPolicy(rawValue: raw) else {
                return Self.fallbackReduceMotionPolicy
            }
            return policy
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.reduceMotionPolicy)
            didChange()
        }
    }

    var startWithSidebarCollapsed: Bool {
        get {
            guard let stored = defaults.object(forKey: Key.startWithSidebarCollapsed) as? NSNumber,
                  CFGetTypeID(stored) == CFBooleanGetTypeID() else {
                return Self.fallbackStartWithSidebarCollapsed
            }
            return stored.boolValue
        }
        set {
            defaults.set(newValue, forKey: Key.startWithSidebarCollapsed)
            didChange()
        }
    }

    var fetchMissingArtworkFromApple: Bool {
        get {
            guard let stored = defaults.object(forKey: Key.fetchMissingArtworkFromApple) as? NSNumber,
                  CFGetTypeID(stored) == CFBooleanGetTypeID() else {
                return Self.fallbackFetchMissingArtworkFromApple
            }
            return stored.boolValue
        }
        set {
            defaults.set(newValue, forKey: Key.fetchMissingArtworkFromApple)
            didChange()
        }
    }

    /// Resolves the effective reduce-motion preference. Pass `systemSetting`
    /// in tests to stay independent of the host's accessibility settings.
    func shouldReduceMotion(systemSetting: Bool? = nil) -> Bool {
        let system = systemSetting ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        return reduceMotionPolicy.shouldReduceMotion(systemSetting: system)
    }

    /// Override suitable for views that accept a reduce-motion override:
    /// `nil` follows system, otherwise forces the resolved value.
    var replayReduceMotionOverride: Bool? {
        switch reduceMotionPolicy {
        case .followSystem: return nil
        case .alwaysReduce: return true
        case .neverReduce: return false
        }
    }

    /// Restores every managed preference to its fallback value.
    func resetToDefaults() {
        for key in Key.all {
            defaults.removeObject(forKey: key)
        }
        // Legacy dark/light/system preference from older builds; the app is dark-only.
        defaults.removeObject(forKey: "amstats.settings.appearance")
        didChange()
    }

    private func didChange() {
        objectWillChange.send()
        NotificationCenter.default.post(name: .appSettingsDidChange, object: self)
    }
}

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
