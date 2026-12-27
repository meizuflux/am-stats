import CoreGraphics
import Foundation

/// Persisted UI state for the dashboard window. Contains only structural
/// values (frame, section, range, period bounds, sidebar visibility) and never
/// artist names, search queries, or other personal listening labels.
struct SessionState: Codable, Equatable {
    struct Frame: Codable, Equatable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        init(rect: NSRect) {
            self.init(
                x: Double(rect.origin.x),
                y: Double(rect.origin.y),
                width: Double(rect.size.width),
                height: Double(rect.size.height)
            )
        }

        var isUsable: Bool {
            x.isFinite && y.isFinite && width.isFinite && height.isFinite
                && width > 0 && height > 0
        }

        var rect: NSRect {
            NSRect(x: x, y: y, width: width, height: height)
        }
    }

    /// Identifies a Years/Eras period by kind and day bounds only, so no
    /// user-visible listening labels need to be persisted or logged.
    struct Period: Codable, Equatable {
        var kind: String
        var lowerDay: Int
        var upperDay: Int

        var isUsable: Bool {
            (kind == "year" || kind == "era") && lowerDay <= upperDay
        }
    }

    var windowFrame: Frame?
    var section: Int?
    var sidebarCollapsed: Bool?
    var overviewRange: Int?
    var overviewCustomDays: Int?
    var overviewPeriod: Period?
    var homeUsesLatestYear: Bool?
    var homeCalendarYear: Int?

    init(
        windowFrame: Frame? = nil,
        section: Int? = nil,
        sidebarCollapsed: Bool? = nil,
        overviewRange: Int? = nil,
        overviewCustomDays: Int? = nil,
        overviewPeriod: Period? = nil
    ) {
        self.windowFrame = windowFrame
        self.section = section
        self.sidebarCollapsed = sidebarCollapsed
        self.overviewRange = overviewRange
        self.overviewCustomDays = overviewCustomDays
        self.overviewPeriod = overviewPeriod
    }

    var resolvedSection: HistorySection? {
        section.flatMap(HistorySection.init(rawValue:))
    }

    var resolvedRange: TimeRange? {
        overviewRange.flatMap(TimeRange.init(rawValue:))
    }

    /// Drops unknown or out-of-range values while preserving the remaining
    /// valid fields, so a partially stale store still restores safely.
    func sanitized() -> SessionState {
        var copy = self
        if copy.resolvedSection == nil { copy.section = nil }
        if copy.resolvedRange == nil { copy.overviewRange = nil }
        if copy.resolvedRange == .custom {
            if let days = copy.overviewCustomDays, days >= 1, days <= 10_000 {
                // Kept as-is; the controller clamps to available history on restore.
            } else {
                copy.overviewRange = nil
                copy.overviewCustomDays = nil
            }
        } else {
            copy.overviewCustomDays = nil
        }
        if let frame = copy.windowFrame, !frame.isUsable { copy.windowFrame = nil }
        if let period = copy.overviewPeriod, !period.isUsable { copy.overviewPeriod = nil }
        return copy
    }
}

/// UserDefaults-backed persistence for `SessionState`, injectable with an
/// isolated suite for tests.
struct SessionStateStore {
    static let storageKey = "amstats.sessionState"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Production reads/writes standard defaults. Under the test runner each
    /// access gets a cleared volatile suite so unrelated controller tests never
    /// inherit UI state from one another; integration tests inject their own
    /// isolated suite explicitly.
    static var shared: SessionStateStore {
        if isRunningUnderXCTest {
            let suiteName = "ListeningHistory.SessionState.volatile"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            return SessionStateStore(defaults: defaults)
        }
        return SessionStateStore(defaults: .standard)
    }

    static var isRunningUnderXCTest: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func load() -> SessionState? {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode(SessionState.self, from: data) else {
            return nil
        }
        return decoded.sanitized()
    }

    func save(_ state: SessionState) {
        guard let data = try? JSONEncoder().encode(state.sanitized()) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.storageKey)
    }
}

/// Pure window-frame validation and clamping shared by production restore and
/// tests. Invalid, tiny, or fully offscreen frames fall back to the default
/// 1140×854 size centered on the primary visible screen.
enum SessionFrameClamp {
    static let defaultSize = CGSize(width: 1140, height: 854)
    static let minimumSize = CGSize(width: 900, height: 660)

    static func resolve(saved: SessionState.Frame?, visibleFrames: [NSRect]) -> NSRect {
        let screens = visibleFrames.filter {
            $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0
        }
        let primary = screens.first ?? NSRect(
            x: 0, y: 0, width: defaultSize.width, height: defaultSize.height
        )

        func centeredDefault(on screen: NSRect) -> NSRect {
            let width = min(defaultSize.width, screen.width)
            let height = min(defaultSize.height, screen.height)
            return NSRect(
                x: screen.midX - width / 2,
                y: screen.midY - height / 2,
                width: width,
                height: height
            )
        }

        guard let saved, saved.isUsable else {
            return centeredDefault(on: primary)
        }
        let raw = saved.rect
        guard raw.width >= minimumSize.width, raw.height >= minimumSize.height else {
            return centeredDefault(on: primary)
        }
        guard !screens.isEmpty else { return raw }

        var bestScreen: NSRect?
        var bestArea: CGFloat = 0
        for screen in screens {
            let intersection = raw.intersection(screen)
            guard !intersection.isNull else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestScreen = screen
            }
        }
        guard let screen = bestScreen, bestArea > 0 else {
            return centeredDefault(on: primary)
        }

        let width = min(raw.width, screen.width)
        let height = min(raw.height, screen.height)
        let x = min(max(raw.minX, screen.minX), screen.maxX - width)
        let y = min(max(raw.minY, screen.minY), screen.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }
}
