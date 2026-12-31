import Foundation
import Observation

extension Notification.Name {
    static let appSettingsDidChange = Notification.Name("ListeningHistory.appSettingsDidChange")
}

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

/// Persisted maximum disk size for the app-wide Apple CDN artwork cache.
enum ArtworkCacheLimit: Int, CaseIterable, Sendable {
    case megabytes250 = 250
    case megabytes500 = 500
    case gigabytes1 = 1024
    case unlimited = 0

    static let fallback: ArtworkCacheLimit = .megabytes500

    var title: String {
        switch self {
        case .megabytes250: return "250 MB"
        case .megabytes500: return "500 MB"
        case .gigabytes1: return "1 GB"
        case .unlimited: return "Unlimited"
        }
    }

    /// Byte budget; `nil` means unlimited.
    var byteCount: Int? {
        guard rawValue > 0 else { return nil }
        return rawValue * 1024 * 1024
    }

    var maxBytesForDefaults: Int { byteCount ?? 0 }

    init(maxBytes: Int) {
        switch maxBytes {
        case 250 * 1024 * 1024:
            self = .megabytes250
        case 500 * 1024 * 1024:
            self = .megabytes500
        case 1024 * 1024 * 1024:
            self = .gigabytes1
        case 0:
            self = .unlimited
        default:
            self = Self.fallback
        }
    }

    /// Thread-safe read for non-main-actor cache writers (e.g. AppleArtworkFetcher).
    static func currentMaxBytes(defaults: UserDefaults = .standard) -> Int? {
        guard let stored = defaults.object(forKey: AppSettings.Key.artworkCacheMaxBytes) as? NSNumber else {
            return fallback.byteCount
        }
        return ArtworkCacheLimit(maxBytes: stored.intValue).byteCount
    }
}

@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Key {
        static let prefix = "amstats.settings."
        static let defaultRange = prefix + "defaultRange"
        static let reduceMotionPolicy = prefix + "reduceMotionPolicy"
        static let startWithSidebarCollapsed = prefix + "startWithSidebarCollapsed"
        static let fetchMissingArtworkFromApple = prefix + "fetchMissingArtworkFromApple"
        static let artworkCacheMaxBytes = prefix + "artworkCacheMaxBytes"
        static let startAtSubscription = SubscriptionScope.settingKey
        static let all: [String] = [
            defaultRange,
            reduceMotionPolicy,
            startWithSidebarCollapsed,
            fetchMissingArtworkFromApple,
            artworkCacheMaxBytes,
            startAtSubscription
        ]
    }

    static let fallbackDefaultRange: TimeRange = .days30
    static let fallbackReduceMotionPolicy: ReduceMotionPolicy = .followSystem
    static let fallbackStartWithSidebarCollapsed = false
    static let fallbackFetchMissingArtworkFromApple = false
    static let fallbackArtworkCacheMaxBytes = 500 * 1024 * 1024
    static let fallbackStartAtSubscription = SubscriptionScope.fallbackEnabled

    @ObservationIgnored let defaults: UserDefaults

    /// Coarse change signal for the UserDefaults-backed computed properties
    /// below: getters touch it so SwiftUI tracks reads, `didChange()` bumps it.
    private var changeRevision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var defaultRange: TimeRange {
        get {
            _ = changeRevision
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
            _ = changeRevision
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
            _ = changeRevision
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
            _ = changeRevision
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

    /// When on, every "all time" display starts at the first listening day of the
    /// user's Apple Music subscription. Earlier listening is hidden, not deleted.
    var startAtSubscription: Bool {
        get {
            _ = changeRevision
            return SubscriptionScope.isEnabled(defaults: defaults)
        }
        set {
            defaults.set(newValue, forKey: Key.startAtSubscription)
            didChange()
        }
    }

    /// Persisted byte budget for the app-wide Apple CDN artwork cache.
    var artworkCacheMaxBytes: Int {
        get {
            _ = changeRevision
            guard let stored = defaults.object(forKey: Key.artworkCacheMaxBytes) as? NSNumber else {
                return Self.fallbackArtworkCacheMaxBytes
            }
            return ArtworkCacheLimit(maxBytes: stored.intValue).maxBytesForDefaults
        }
        set {
            defaults.set(
                ArtworkCacheLimit(maxBytes: newValue).maxBytesForDefaults,
                forKey: Key.artworkCacheMaxBytes
            )
            didChange()
        }
    }

    var artworkCacheLimit: ArtworkCacheLimit {
        get {
            _ = changeRevision
            return ArtworkCacheLimit(maxBytes: artworkCacheMaxBytes)
        }
        set {
            defaults.set(newValue.maxBytesForDefaults, forKey: Key.artworkCacheMaxBytes)
            didChange()
        }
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
        didChange()
    }

    private func didChange() {
        changeRevision &+= 1
        NotificationCenter.default.post(name: .appSettingsDidChange, object: self)
    }
}
