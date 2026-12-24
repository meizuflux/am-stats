import Foundation

/// Pure presentation helpers for the Replay archive and insight ranking.
enum InsightPresentation {
    static let replayCommand = "just replay"

    static func periodTitle(for key: String) -> String {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 1, key.count == 4, Int(key) != nil { return key }
        if parts.count == 2, key.count == 7, Int(parts[0]) != nil, let month = Int(parts[1]),
           (1...12).contains(month) {
            return "\(CivilDate.monthNames[month - 1]) \(parts[0])"
        }
        return key
    }

    static func calendarDayCount(for period: ReplayPeriod) -> Int? {
        guard let first = CivilDate.parseISO(period.firstDay),
              let last = CivilDate.parseISO(period.lastDay),
              last.dayNumber >= first.dayNumber else { return nil }
        return last.dayNumber - first.dayNumber + 1
    }

    static func rangeLabel(for period: ReplayPeriod) -> String {
        guard let first = CivilDate.parseISO(period.firstDay),
              let last = CivilDate.parseISO(period.lastDay),
              last.dayNumber >= first.dayNumber else {
            return "\(period.firstDay) – \(period.lastDay)"
        }
        return TimeRange.rangeLabel(start: first, end: last)
    }

    static func formattedDate(_ iso: String) -> String {
        CivilDate.parseISO(iso)?.monthDayYear ?? iso
    }

    static func rankedInsights(_ all: [ListeningInsight], periodKey: String?) -> [ListeningInsight] {
        guard let periodKey else { return [] }
        return all
            .filter { $0.period == periodKey }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.title != rhs.title { return lhs.title < rhs.title }
                return lhs.id < rhs.id
            }
    }

    static func kindLabel(_ kind: String) -> String {
        let trimmed = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Insight" }
        return trimmed
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    static func sourceSummary(sourcePath: String?, through: String, insightCount: Int) -> String {
        let archiveName = "replay.json"
        let insightName = "insights.json"
        let throughText = formattedDate(through)
        let entries = "\(insightCount) \(insightCount == 1 ? "insight" : "insights")"
        if let sourcePath, URL(fileURLWithPath: sourcePath).lastPathComponent == "dashboard.json" {
            return "Source · \(archiveName) + \(insightName) beside dashboard.json · through \(throughText) · \(entries)"
        }
        return "Source · \(archiveName) + \(insightName) · through \(throughText) · \(entries)"
    }
}

struct InsightCoverage: Equatable {
    let periodTitle: String
    let rangeText: String
    let recordedText: String
    let activeDaysText: String
    let activeDaysCaption: String
    let playsText: String
    let artistsText: String
    let songsText: String
    let isPartial: Bool

    init(period: ReplayPeriod) {
        periodTitle = InsightPresentation.periodTitle(for: period.key)
        rangeText = InsightPresentation.rangeLabel(for: period)
        recordedText = FormatSupport.formatDuration(milliseconds: period.milliseconds)
        let calendarDays = InsightPresentation.calendarDayCount(for: period) ?? max(period.activeDays, 1)
        activeDaysText = "\(period.activeDays) / \(calendarDays)"
        activeDaysCaption = period.partial ? "Active days · partial" : "Active days"
        playsText = "\(period.plays)"
        artistsText = "\(period.artistCount)"
        songsText = "\(period.songCount)"
        isPartial = period.partial
    }
}
