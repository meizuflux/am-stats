import Foundation

// MARK: - Snapshot JSON handoff

/// Shared handoff at `analysis/local/dashboard.json`:
/// schemaVersion == 1, endDate is the latest included local day (YYYY-MM-DD),
/// rows are positive-millisecond aggregates grouped by (date, artist, genre).
struct DashboardDocument: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let endDate: String
    let rows: [DashboardRow]
}

struct DashboardRow: Codable, Sendable, Equatable {
    let date: String
    let artist: String?
    let genre: String?
    let milliseconds: Int64
}

/// Pre-indexed compact record for fast day-window filtering.
/// `milliseconds` is always kept as a positive integer so rounding happens only
/// after aggregation (never per row).
struct IndexedEntry: Sendable, Equatable {
    let daysAgo: Int // relative to the snapshot's endDate; 0 = endDate
    let artistIndex: Int
    let genreIndex: Int
    let milliseconds: Int64
}

enum TimeRange: Int, CaseIterable, Sendable {
    case days7 = 7
    case days30 = 30
    case days90 = 90
    case allTime = 0
    /// Custom relative range (last N days). The day count lives on the store/snapshot.
    case custom = -1

    /// Presets offered in settings and menu/shortcut mapping. Custom is selected
    /// only through the Overview range editor.
    static var allCases: [TimeRange] { [.days7, .days30, .days90, .allTime] }

    var isAllTime: Bool { self == .allTime }
    var isCustom: Bool { self == .custom }

    var label: String {
        switch self {
        case .days7: return "7 Days"
        case .days30: return "30 Days"
        case .days90: return "90 Days"
        case .allTime: return "All Time"
        case .custom: return "Custom"
        }
    }

    var shortLabel: String {
        switch self {
        case .days7: return "7D"
        case .days30: return "30D"
        case .days90: return "90D"
        case .allTime: return "ALL"
        case .custom: return "Custom"
        }
    }

    /// Fixed day count for the relative ranges. All Time uses actual snapshot bounds instead.
    var dayCount: Int {
        switch self {
        case .days7: return 7
        case .days30: return 30
        case .days90: return 90
        case .allTime, .custom: return 0
        }
    }

    func startDayNumber(endDayNumber: Int, earliestDayNumber: Int? = nil, customDayCount: Int? = nil) -> Int {
        if isAllTime {
            return min(endDayNumber, earliestDayNumber ?? endDayNumber)
        }
        if isCustom {
            return endDayNumber - (max(1, customDayCount ?? 30) - 1)
        }
        return endDayNumber - (dayCount - 1)
    }

    func dayCount(endDayNumber: Int, earliestDayNumber: Int? = nil, customDayCount: Int? = nil) -> Int {
        if isAllTime {
            return max(1, endDayNumber - startDayNumber(endDayNumber: endDayNumber, earliestDayNumber: earliestDayNumber) + 1)
        }
        if isCustom {
            return max(1, customDayCount ?? 30)
        }
        return dayCount
    }

    func displaySpan(endDayNumber: Int, earliestDayNumber: Int? = nil, customDayCount: Int? = nil) -> String {
        let start = CivilDate.fromDayNumber(startDayNumber(
            endDayNumber: endDayNumber,
            earliestDayNumber: earliestDayNumber,
            customDayCount: customDayCount
        ))
        let end = CivilDate.fromDayNumber(endDayNumber)
        return Self.rangeLabel(start: start, end: end)
    }

    static func rangeLabel(start: CivilDate, end: CivilDate) -> String {
        if start == end {
            return start.monthDayYear
        }
        let startText = start.year == end.year
            ? start.shortMonthDay
            : start.monthDayYear
        return "\(startText) – \(end.monthDayYear)"
    }

    static func rangeLabel(firstISO: String, lastISO: String) -> String {
        guard let first = CivilDate.parseISO(firstISO),
              let last = CivilDate.parseISO(lastISO) else {
            return "\(firstISO) – \(lastISO)"
        }
        return rangeLabel(start: first, end: last)
    }
}

enum ChartGranularity: String, Sendable {
    case day
    case month
    case year

    var noun: String { rawValue }
}

/// One chart slot. Daily ranges have one bucket per day; long All Time spans
/// aggregate calendar months or years while preserving exact milliseconds.
struct ChartBucket: Sendable, Equatable {
    let key: String
    let isoStart: String
    let isoEnd: String
    let shortLabel: String
    let weekdayLabel: String
    let tooltipLabel: String
    let milliseconds: Int64
    let minutes: Int
    let topArtist: String?
    let topArtistMilliseconds: Int64
    let topArtistMinutes: Int
    let artistCount: Int
    let hasUnknownArtist: Bool
}

struct UnassignedArtistStat: Sendable, Equatable {
    static let displayName = "Unassigned artist"
    static let explanation = "Recorded playback with no artist attribution. It counts toward total time and genre shares, but is not a ranked artist or unique artist. Click to filter; Esc or Show All clears."

    let index: Int
    let milliseconds: Int64
    let minutes: Int
    let share: Double
    let activeDays: Int
}

struct DailyPoint: Sendable, Equatable {
    let isoDay: String
    let shortLabel: String
    let weekdayLabel: String
    let tooltipLabel: String
    let milliseconds: Int64
    let minutes: Int // rounded once from the day's aggregated milliseconds
    let topArtist: String?
    let topArtistMilliseconds: Int64
    let topArtistMinutes: Int
    let artistCount: Int // distinct attributed artists on this day (unknown excluded)
    let hasUnknownArtist: Bool
}

struct ArtistStat: Sendable, Equatable {
    let rank: Int
    let index: Int
    let name: String
    let genre: String
    let milliseconds: Int64
    let minutes: Int // rounded once from the artist's aggregated milliseconds
    let share: Double
    let activeDays: Int
    let isUnknown: Bool
}

struct GenreStat: Sendable, Equatable {
    let index: Int
    let key: String // stable hover/filter identity (never collides with "Other")
    let name: String
    let milliseconds: Int64
    let minutes: Int // rounded once from the genre bucket's aggregated milliseconds
    let share: Double
    let windowMilliseconds: Int64
    let windowMinutes: Int
    let shareOfWindowGenre: Double
    let isOther: Bool
    let isUnknown: Bool
    let memberCount: Int // 1 for ordinary genres; >1 for the aggregated Other bucket
}

struct CivilDate: Sendable, Equatable, Hashable {
    let year: Int
    let month: Int // 1...12
    let day: Int   // 1...31

    static let monthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]
    // Days since 1970-01-01 (Thursday = 4).
    static let weekdayNames = [
        "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"
    ]

    /// Howard Hinnant's proleptic Gregorian days-since-Unix-epoch algorithm.
    /// Zero allocations, timezone-independent.
    var dayNumber: Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let m = month
        let mp = m > 2 ? m - 3 : m + 9
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    var shortMonthDay: String {
        "\(Self.monthNames[month - 1]) \(day)"
    }

    var monthDayYear: String {
        "\(Self.monthNames[month - 1]) \(day), \(year)"
    }

    var weekdayIndex: Int {
        ((dayNumber % 7) + 7) % 7
    }

    var axisWeekdayLabel: String {
        "\(Self.weekdayNames[weekdayIndex]) \(day)"
    }

    var tooltipLabel: String {
        "\(Self.weekdayNames[weekdayIndex]), \(Self.monthNames[month - 1]) \(day), \(year)"
    }

    /// Listening-history handoff dates are limited to plausible Gregorian years
    /// and a bounded span so a hostile snapshot cannot force per-day caches or
    /// chart arrays to materialize across millennia.
    static let supportedYears = 1900...2100
    static let maximumSupportedSpanDays = 50 * 366

    static func isSupported(_ date: CivilDate) -> Bool {
        supportedYears.contains(date.year)
    }

    static func parseISO(_ string: String) -> CivilDate? {
        let bytes = string.utf8
        guard bytes.count == 10 else { return nil }
        let arr = Array(bytes)
        guard arr[4] == 45, arr[7] == 45 else { return nil }
        func digit(_ b: UInt8) -> Int? {
            b >= 48 && b <= 57 ? Int(b - 48) : nil
        }
        guard let y0 = digit(arr[0]), let y1 = digit(arr[1]),
              let y2 = digit(arr[2]), let y3 = digit(arr[3]),
              let m0 = digit(arr[5]), let m1 = digit(arr[6]),
              let d0 = digit(arr[8]), let d1 = digit(arr[9]) else {
            return nil
        }
        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        guard year >= 1 else { return nil }
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let candidate = CivilDate(year: year, month: month, day: day)
        // Round-trip rejects impossible civil dates such as 2024-02-30.
        guard CivilDate.fromDayNumber(candidate.dayNumber) == candidate else { return nil }
        return candidate
    }

    static func fromDayNumber(_ z: Int) -> CivilDate {
        let shifted = z + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = shifted - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let year = y + (m <= 2 ? 1 : 0)
        return CivilDate(year: year, month: m, day: d)
    }
}

enum SafeMath {
    static func adding(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : sum
    }

    static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        if overflow {
            return rhs >= 0 ? Int64.max : Int64.min
        }
        return sum
    }

    static func adding(_ lhs: Int, _ rhs: Int) -> Int? {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : sum
    }

    static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        if overflow {
            return rhs >= 0 ? Int.max : Int.min
        }
        return sum
    }

    static func sum(_ values: some Sequence<Int64>) -> Int64? {
        var total: Int64 = 0
        for value in values {
            guard let next = adding(total, value) else { return nil }
            total = next
        }
        return total
    }
}

/// Cross-sibling handoff validation shared by replay, statistics, songs and
/// insight loaders. Sibling `through` dates come from independent source
/// cutoffs: Daily Tracks aggregates (Replay, Statistics, Songs, Insights) can
/// end earlier than the dashboard's Play Activity `endDate`. When a readable
/// dashboard header is beside them, a sibling is compatible if its `through`
/// is a supported ISO date on or before the dashboard `endDate`; future,
/// malformed, or wrong-schema dates are rejected.
enum HandoffContract {
    private struct DashboardHeader: Decodable {
        let schemaVersion: Int
        let endDate: String
    }

    static func dashboardEndDate(inDirectoryOf fileURL: URL) -> String? {
        let directory = fileURL.deletingLastPathComponent()
        let dashboardURL = directory.appendingPathComponent("dashboard.json")
        if let data = try? Data(contentsOf: dashboardURL, options: .mappedIfSafe),
           let header = try? JSONDecoder().decode(DashboardHeader.self, from: data),
           header.schemaVersion == 1,
           let date = CivilDate.parseISO(header.endDate),
           CivilDate.isSupported(date) {
            return header.endDate
        }
        let databaseURL = directory.appendingPathComponent(ListeningDatabaseLocation.fileName)
        guard let coverage = try? ListeningDatabase.coverage(at: databaseURL) else { return nil }
        for candidate in [coverage.activityEndDate, coverage.dailyTracksThroughDate] {
            guard let raw = candidate, !raw.isEmpty,
                  let date = CivilDate.parseISO(raw), CivilDate.isSupported(date) else { continue }
            return raw
        }
        return nil
    }

    static func dashboardEndDate(besideDashboardPath path: String?) -> String? {
        guard ListeningDatabaseLocation.acceptsSourcePath(path),
              let path else { return nil }
        return dashboardEndDate(inDirectoryOf: URL(fileURLWithPath: path))
    }

    static func throughCompatibleWithDashboard(_ through: String, inDirectoryOf fileURL: URL) -> Bool {
        guard let expected = dashboardEndDate(inDirectoryOf: fileURL) else { return true }
        return throughIsOnOrBeforeDashboardEnd(through, expected: expected)
    }

    static func throughCompatibleWithDashboard(_ through: String, besideDashboardPath path: String?) -> Bool {
        guard let expected = dashboardEndDate(besideDashboardPath: path) else { return true }
        return throughIsOnOrBeforeDashboardEnd(through, expected: expected)
    }

    /// Compatibility aliases for callers that ask whether a sibling through
    /// date matches the dashboard handoff window (on or before its end date).
    static func throughMatchesDashboard(_ through: String, inDirectoryOf fileURL: URL) -> Bool {
        throughCompatibleWithDashboard(through, inDirectoryOf: fileURL)
    }

    static func throughMatchesDashboard(_ through: String, besideDashboardPath path: String?) -> Bool {
        throughCompatibleWithDashboard(through, besideDashboardPath: path)
    }

    private static func throughIsOnOrBeforeDashboardEnd(_ through: String, expected: String) -> Bool {
        guard let throughDay = CivilDate.parseISO(through),
              CivilDate.isSupported(throughDay),
              let expectedDay = CivilDate.parseISO(expected),
              CivilDate.isSupported(expectedDay) else { return false }
        return throughDay.dayNumber <= expectedDay.dayNumber
    }

    /// True when a sibling handoff file exists beside a `dashboard.json`
    /// snapshot, letting views distinguish "not found" from "unreadable".
    static func siblingExists(_ fileName: String, beside path: String?) -> Bool {
        guard ListeningDatabaseLocation.acceptsSourcePath(path), let path else { return false }
        let sibling = URL(fileURLWithPath: path)
            .deletingLastPathComponent()
            .appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: sibling.path)
    }

    /// Rejects NUL and other ASCII control characters in user-facing text fields.
    static func isCleanText(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return !(v < 0x20 || v == 0x7F)
        }
    }
}

enum FormatSupport {
    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSize = 3
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()

    /// Rounds aggregated milliseconds to whole minutes exactly once.
    static func roundedMinutes(milliseconds: Int64) -> Int {
        guard milliseconds > 0 else { return 0 }
        return Int((Double(milliseconds) / 60_000.0).rounded())
    }

    static func roundedMinutes(milliseconds: Double) -> Int {
        guard milliseconds > 0 else { return 0 }
        return Int((milliseconds / 60_000.0).rounded())
    }

    static func formatDuration(minutes: Int) -> String {
        let safe = max(0, minutes)
        let hours = safe / 60
        let mins = safe % 60
        if hours == 0 { return "\(mins)m" }
        if mins == 0 { return "\(hours)h" }
        return "\(hours)h \(mins)m"
    }

    static func formatDuration(milliseconds: Int64) -> String {
        let mins = roundedMinutes(milliseconds: milliseconds)
        if milliseconds > 0 && mins == 0 { return "<1m" }
        return formatDuration(minutes: mins)
    }

    static func groupedInteger(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func formatMinutes(_ minutes: Int) -> String {
        let num = groupedInteger(minutes)
        return "\(num) minutes"
    }

    static func formatMinutes(milliseconds: Int64) -> String {
        formatMinutes(roundedMinutes(milliseconds: milliseconds))
    }

    static func formatMinutesShort(_ minutes: Int) -> String {
        let num = groupedInteger(minutes)
        return "\(num) min"
    }

    static func formatMinutesShort(milliseconds: Int64) -> String {
        let mins = roundedMinutes(milliseconds: milliseconds)
        if milliseconds > 0 && mins == 0 { return "<1 min" }
        return formatMinutesShort(mins)
    }

    static func formatPercent(_ share: Double) -> String {
        String(format: "%.1f%%", share * 100.0)
    }

    static func formatWholePercent(_ share: Double) -> String {
        "\(Int((share * 100.0).rounded()))%"
    }

    static func isDashboardPath(_ path: String?) -> Bool {
        guard let path else { return false }
        return URL(fileURLWithPath: path).lastPathComponent == "dashboard.json"
    }

    /// Builds the shared provenance summary, e.g.
    /// `Source · statistics.json beside dashboard.json · through Mar 15, 2024 · 3 periods`.
    static func sourceSummary(
        files: String,
        besideDashboard: Bool,
        through: String? = nil,
        details: [String] = [],
        includeSourcePrefix: Bool = true
    ) -> String {
        var parts: [String] = []
        if includeSourcePrefix { parts.append("Source") }
        parts.append(besideDashboard ? "\(files) beside dashboard.json" : files)
        if let through { parts.append("through \(through)") }
        parts.append(contentsOf: details)
        return parts.joined(separator: " · ")
    }

    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Formats a `"YYYY-MM"` key as `"Mon YYYY"` (returns the input unchanged if malformed).
    static func monthLabel(_ key: String) -> String {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let month = Int(parts[1]), (1...12).contains(month) else { return key }
        return "\(CivilDate.monthNames[month - 1]) \(parts[0])"
    }
}
