import AppKit

// MARK: - Archive (amstats.metrics.topography, schemaVersion 1)

struct TopographyYearSlice: Codable, Sendable, Equatable {
    let monthHour: [[Int64]]
    let totalMs: Int64
    let weekdayHour: [[Int64]]?
    let monthWeekdayHour: [[[Int64]]]?

    init(
        monthHour: [[Int64]],
        totalMs: Int64,
        weekdayHour: [[Int64]]? = nil,
        monthWeekdayHour: [[[Int64]]]? = nil
    ) {
        self.monthHour = monthHour
        self.totalMs = totalMs
        self.weekdayHour = weekdayHour
        self.monthWeekdayHour = monthWeekdayHour
    }

    var usableWeekdayHour: [[Int64]]? {
        guard let weekdayHour, weekdayHour.count == 7,
              weekdayHour.allSatisfy({ $0.count == 24 }) else { return nil }
        return weekdayHour
    }

    var usableMonthWeekdayHour: [[[Int64]]]? {
        guard let monthWeekdayHour, monthWeekdayHour.count == 12,
              monthWeekdayHour.allSatisfy({ month in
                  month.count == 7 && month.allSatisfy { $0.count == 24 }
              }) else { return nil }
        return monthWeekdayHour
    }
}

struct TopographyStreaks: Codable, Sendable, Equatable {
    let activeDays: Int
    let currentStreak: Int
    let longestStreak: Int
    let longestStreakStart: String?
    let longestStreakEnd: String?
}

struct TopographyEnvironmentItem: Codable, Sendable, Equatable {
    let label: String
    let ms: Int64
    let share: Double
}

struct TopographyPeakMonthHour: Codable, Sendable, Equatable {
    let month: Int
    let hour: Int
    let ms: Int64
}

struct TopographyPeaks: Codable, Sendable, Equatable {
    let peakHour: Int
    let peakWeekday: Int
    let peakMonth: Int
    let peakMonthHour: TopographyPeakMonthHour
}

struct TopographyArchive: Codable, Sendable, Equatable {
    static let fileName = "topography.json"

    let schemaVersion: Int
    let throughDate: String?
    let totalRowsRead: Int
    let validRows: Int
    let totalMs: Int64
    let timezoneNote: String
    let byHour: [Int64]
    let byWeekday: [Int64]
    let byWeekdayHour: [[Int64]]
    let byMonthHour: [[Int64]]
    let byYear: [String: TopographyYearSlice]
    let streaks: TopographyStreaks
    let environment: [TopographyEnvironmentItem]
    let peaks: TopographyPeaks

    var hasUsableShape: Bool {
        byHour.count == 24
            && byWeekday.count == 7
            && byWeekdayHour.count == 7
            && byWeekdayHour.allSatisfy { $0.count == 24 }
            && byMonthHour.count == 12
            && byMonthHour.allSatisfy { $0.count == 24 }
            && byYear.values.allSatisfy {
                $0.monthHour.count == 12 && $0.monthHour.allSatisfy { $0.count == 24 }
            }
    }

    func weekdayHourGrid(for period: ListeningPeriod) -> [[Int64]]? {
        let start = CivilDate.fromDayNumber(period.days.lowerBound)
        let end = CivilDate.fromDayNumber(period.days.upperBound)
        guard let through = throughDate.flatMap(CivilDate.parseISO),
              through.dayNumber >= period.days.upperBound else { return nil }
        switch period.kind {
        case .year:
            guard start.year == period.startYear, end.year == period.startYear else { return nil }
            return byYear[String(period.startYear)]?.usableWeekdayHour
        case .month:
            guard start.year == period.startYear, start.month == period.startMonth,
                  end.year == period.startYear, end.month == period.startMonth else { return nil }
            return byYear[String(period.startYear)]?.usableMonthWeekdayHour?[period.startMonth - 1]
        case .era:
            return nil
        }
    }

    static func decode(_ data: Data) -> TopographyArchive? {
        guard let archive = try? JSONDecoder().decode(TopographyArchive.self, from: data),
              archive.schemaVersion == 1,
              archive.hasUsableShape else {
            return nil
        }
        return archive
    }

    /// Loads `topography.json` beside `listening.duckdb` or a legacy
    /// `dashboard.json`, returning nil when the handout is missing, unreadable,
    /// malformed, or has a foreign schema.
    static func load(beside dashboardPath: String?) -> TopographyArchive? {
        guard let dashboardPath, ListeningDatabaseLocation.acceptsSourcePath(dashboardPath) else {
            return nil
        }
        let dashboardURL = URL(fileURLWithPath: dashboardPath)
        let directory = dashboardURL.deletingLastPathComponent()
        let url: URL
        if SnapshotGeneration.isGeneration(directory) {
            guard let verified = SnapshotGeneration.verifiedTopography(in: directory) else { return nil }
            url = verified
        } else {
            url = directory.appendingPathComponent(fileName)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        return decode(data)
    }
}

// MARK: - Listening Topography plot

func topographyCellCenter(month: Int, hour: Int, in plot: CGRect) -> CGPoint {
    CGPoint(x: plot.minX + (CGFloat(hour) + 0.5) * plot.width / 24,
            y: plot.minY + (CGFloat(month) + 0.5) * plot.height / 12)
}
